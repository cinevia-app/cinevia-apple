import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Umwandler des Servers in Einstellungen > Auftraege (Auftrag Engine 10, Schritte 2 und 3):
// - Uebersicht der Warteschlange (`GET /auftraege/uebersicht`, Recht `lesen`): Anzahl je Status, naechster Start und
//   worauf er wartet, Rechenzeit, voraussichtliches Ende, Platz.
// - Einstellungen (`GET/PATCH /einstellungen`, Recht `verwalten`): Nachtfenster, Reihenfolge, gleichzeitig, je Tag.
//   Ohne `verwalten` nur lesen, und zwar aus der Uebersicht (die nennt Fenster, Tagesgrenze und Plaetze).
// - Alle DVDs einreihen (`POST /auftraege/einreihen`, Recht `pflegen`): erst Vorschau (`probe`), dann bestaetigen.

extension ServerVerbindung {
    /// Wie `darfPflegen` fuer `verwalten`: nil, solange `GET /ich` aussteht. Im Rueckfall ohne Rechte-Angabe nein
    /// (Einstellungen des Servers zeigt die App dann nur lesend; das Recht hat selten ein Geraet).
    var darfVerwalten: Bool? {
        if rechteQuelle == .unbekannt { return nil }
        return eingetragen?.rechte.map { $0.contains("verwalten") } ?? false
    }
}

@Observable @MainActor
final class UmwandlerLager {
    enum Stand: String { case unbekannt, da, nicht_unterstuetzt, kein_zugriff, fehler }

    private(set) var uebersicht: Auftragsuebersicht?
    private(set) var uebersichtStand: Stand = .unbekannt
    private(set) var einstellungen: Einstellungen?
    private(set) var einstellungenStand: Stand = .unbekannt
    /// TMDB aus derselben Antwort von `/einstellungen`; nil, solange der Server die Einstellung nicht nennt
    private(set) var tmdb: TMDBStand?
    /// Fehler beim Setzen des TMDB-Schluessels (in der Sprache der App)
    private(set) var tmdbFehler: String?
    /// Fehler beim Lesen oder Setzen der Einstellungen (in der Sprache der App)
    private(set) var einstellungenFehler: String?
    private(set) var speichert = false

    /// Vorschau von "Alle DVDs fuer dieses Geraet umwandeln" (probe), offen als Blatt
    private(set) var vorschau: Einreihung?
    private(set) var vorschauLaedt = false
    var vorschauOffen = false
    private(set) var einreihenFehler: String?
    private(set) var einreihenLaeuft = false
    /// Ergebnis des letzten Einreihens (Meldung des Servers in der Sprache der App)
    private(set) var einreihenText: String?

    /// Hoechstens so viele je Aufruf (Server: 500); mehr bleiben `uebrig` und kommen mit dem naechsten Druck
    static let grenze = Einreihen.grenzeHoechstens

    // MARK: Uebersicht

    func ladeUebersicht(_ server: ServerVerbindung) async {
        guard server.gekoppelt, let c = server.client else { return }
        do {
            uebersicht = try await c.json(Auftragsuebersicht.self, "GET", "/auftraege/uebersicht")
            uebersichtStand = .da
            uebersichtGeladen = Date()
        } catch let f as SteuerFehler where f.status == 404 {
            uebersichtStand = .nicht_unterstuetzt
        } catch let f as SteuerFehler where f.status == 403 {
            uebersichtStand = .kein_zugriff
        } catch {
            // 429 und Netz: alte Zahlen stehen lassen
            if uebersicht == nil { uebersichtStand = .fehler }
        }
    }

    @ObservationIgnored private var uebersichtGeladen: Date?

    /// Beim Nachfragen der Auftragsliste (alle 5 s bei offenen Auftraegen): die Uebersicht nur alle 30 s
    func ladeUebersichtWennAlt(_ server: ServerVerbindung, alter: TimeInterval = 30) async {
        if let g = uebersichtGeladen, Date().timeIntervalSince(g) < alter { return }
        await ladeUebersicht(server)
    }

    // MARK: Einstellungen

    func ladeEinstellungen(_ server: ServerVerbindung) async {
        guard server.gekoppelt, let c = server.client else { return }
        guard server.darfVerwalten != false else {
            einstellungenStand = .kein_zugriff
            return
        }
        do {
            let e = try await c.json(Einstellungen.self, "GET", "/einstellungen")
            einstellungen = e
            tmdb = TMDBStand.aus(e)
            einstellungenStand = .da
            einstellungenFehler = nil
        } catch let f as SteuerFehler where f.status == 404 {
            einstellungenStand = .nicht_unterstuetzt
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "verwalten")
            einstellungenStand = .kein_zugriff
        } catch {
            if einstellungen == nil { einstellungenStand = .fehler }
            einstellungenFehler = Fehlertext.anzeige(error)
        }
    }

    /// PATCH /einstellungen (Recht `verwalten`); danach Uebersicht neu (naechster Start, Ende)
    @discardableResult
    func setze(_ a: EinstellungenAenderung, server: ServerVerbindung) async throws -> Einstellungen {
        try await patch(a, server: server)
    }

    /// TMDB-Schluessel setzen (nil: entfernen). Der Schluessel geht nur an den Server und steht in keinem Protokoll.
    @discardableResult
    func setzeTMDB(_ schluessel: String?, server: ServerVerbindung) async -> Bool {
        do {
            _ = try await patch(EinstellungenAenderung(tmdbSchluessel: schluessel.map { .setzen($0) } ?? .loeschen), server: server)
            tmdbFehler = nil
            print("UMWANDLER tmdb \(schluessel == nil ? "entfernt" : "gesetzt") -> \(tmdb.map { $0.gesetzt ? "gesetzt" : "leer" } ?? "unbekannt")")
            return true
        } catch {
            tmdbFehler = Fehlertext.anzeige(error)
            return false
        }
    }

    private func patch(_ a: EinstellungenAenderung, server: ServerVerbindung) async throws -> Einstellungen {
        guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        speichert = true
        defer { speichert = false }
        do {
            let e = try await c.json(Einstellungen.self, "PATCH", "/einstellungen", koerper: a)
            einstellungen = e
            tmdb = TMDBStand.aus(e)
            einstellungenStand = .da
            einstellungenFehler = nil
            print("UMWANDLER einstellungen \(UmwandlerText.einstellungenKurz(e))")
            await ladeUebersicht(server)
            return e
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "verwalten")
            einstellungenStand = .kein_zugriff
            let g = SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht verwalten (\(f.meldung)).", status: 403,
                                 serverMeldung: f.serverMeldung, anzeige: String(localized: "Einstellungen des Servers brauchen das Recht verwalten."))
            einstellungenFehler = Fehlertext.anzeige(g)
            throw g
        } catch {
            einstellungenFehler = Fehlertext.anzeige(error)
            throw error
        }
    }

    // MARK: Alle DVDs einreihen

    /// Vorschau laden (POST /auftraege/einreihen mit probe); legt nichts an. Mit der Uebersicht fuer die Schaetzung.
    @discardableResult
    func ladeVorschau(_ server: ServerVerbindung) async throws -> Einreihung {
        guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        vorschauLaedt = true
        defer { vorschauLaedt = false }
        einreihenFehler = nil
        do {
            let e = try await c.json(Einreihung.self, "POST", "/auftraege/einreihen", koerper: Einreihen(grenze: Self.grenze, probe: true))
            vorschau = e
            if uebersicht == nil { await ladeUebersicht(server) }
            print("UMWANDLER vorschau moeglich \(e.moeglich), neu \(e.neu), uebrig \(e.uebrig), uebersprungen \(e.uebersprungen?.count ?? 0)")
            return e
        } catch {
            let f = Self.fehler(error, server: server)
            einreihenFehler = Fehlertext.anzeige(f)
            throw f
        }
    }

    /// Einreihen (ohne probe). Die neuen Auftraege zaehlen als eigene (abbrechen in der Liste).
    @discardableResult
    func einreihen(_ server: ServerVerbindung, auftraege: AuftragsLager) async throws -> Einreihung {
        guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        einreihenLaeuft = true
        defer { einreihenLaeuft = false }
        einreihenFehler = nil
        do {
            let e = try await c.json(Einreihung.self, "POST", "/auftraege/einreihen", koerper: Einreihen(grenze: Self.grenze))
            auftraege.merkeEigene(e.titel.compactMap(\.auftragId))
            einreihenText = UmwandlerText.ergebnis(e)
            vorschau = nil
            vorschauOffen = false
            print("UMWANDLER eingereiht neu \(e.neu), uebrig \(e.uebrig), abgelehnt \(e.abgelehnt.count)")
            return e
        } catch {
            let f = Self.fehler(error, server: server)
            einreihenFehler = Fehlertext.anzeige(f)
            throw f
        }
    }

    func vorschauSchliessen() {
        vorschauOffen = false
        vorschau = nil
        einreihenFehler = nil
    }

    private static func fehler(_ error: Error, server: ServerVerbindung) -> Error {
        guard let f = error as? SteuerFehler else { return error }
        if f.status == 403 {
            server.merkeRechte(ohne: "pflegen")
            return SteuerFehler("kein_zugriff", "Dem Zugang fehlt das Recht pflegen (\(f.meldung)).", status: 403, serverMeldung: f.serverMeldung,
                                anzeige: String(localized: "Umwandeln braucht das Recht pflegen."))
        }
        if f.status == 404 {
            return SteuerFehler("nicht_unterstuetzt", "Der Server kennt POST /auftraege/einreihen nicht.", status: 404,
                                anzeige: String(localized: "Der Server kann nicht alle DVDs auf einmal einreihen; jede DVD lässt sich auf ihrer Detailseite umwandeln."))
        }
        return f
    }

    // MARK: Steuerung

    func struktur(_ e: Einreihung) -> JSONWert {
        let s = UmwandlerText.schaetzung(e, uebersicht)
        var o: [String: JSONWert] = [
            "probe": .bool(e.probe), "moeglich": .ganz(e.moeglich), "neu": .ganz(e.neu), "uebrig": .ganz(e.uebrig),
            "filme": .ganz(e.filme), "folgen": .ganz(e.folgen), "stunden": .zahl((e.dauer / 360).rounded() / 10),
            "text": .text(UmwandlerText.ergebnis(e)), "zeilen": .liste(UmwandlerText.vorschauZeilen(e, uebersicht).map { .text($0) }),
            "titel": .liste(e.titel.map { t in
                var o: [String: JSONWert] = ["titel_id": .text(t.titelId), "titel": .text(t.titel)]
                if let a = t.auftragId { o["auftrag_id"] = .text(a) }
                if let p = t.platz { o["platz"] = .ganz(p) }
                if let s = t.serieId { o["serie_id"] = .text(s) }
                return .objekt(o)
            }),
            "abgelehnt": .liste(e.abgelehnt.map { a in
                var o: [String: JSONWert] = ["titel_id": .text(a.titelId), "grund": .text(ServerMeldung.text(a.grundCode, a.grundWerte, sonst: a.grund))]
                if let c = a.grundCode { o["grund_code"] = .text(c) }
                return .objekt(o)
            }),
            "uebersprungen": .liste(UmwandlerText.uebersprungenGruppen(e).map { g in
                ["grund_code": .text(g.code), "text": .text(g.text), "anzahl": .ganz(g.anzahl), "folgen": .ganz(g.folgen)]
            }),
        ]
        if let r = s.rechenSekunden { o["rechenstunden"] = .zahl((r / 360).rounded() / 10) }
        if let n = s.naechte { o["naechte"] = .ganz(n) }
        if let f = e.nachtfenster { o["nachtfenster"] = .text(f) }
        if let f = e.nachtfensterOffen { o["nachtfenster_offen"] = .bool(f) }
        return .objekt(o)
    }

    func struktur(uebersicht u: Auftragsuebersicht) -> JSONWert {
        var o: [String: JSONWert] = ["anzahl": .objekt(u.anzahl.mapValues { .ganz($0) }), "video": .objekt(u.video.mapValues { .ganz($0) }),
                                     "heute_begonnen": .ganz(u.heuteBegonnen), "film_sekunden": .zahl(u.filmSekunden),
                                     "belegt": .zahl(Double(u.belegt)), "zeilen": .liste(UmwandlerText.uebersichtZeilen(u).map { .text($0) }),
                                     "text": .text(ServerMeldung.text(u.meldungCode, u.meldungWerte, sonst: u.meldung))]
        if let v = u.nachtfenster { o["nachtfenster"] = .text(v) }
        if let v = u.naechsterStart { o["naechster_start"] = .text(v) }
        if let v = u.wartetAuf { o["wartet_auf"] = .text(v) }
        if let v = u.geschwindigkeit { o["geschwindigkeit"] = .zahl(v) }
        if let v = u.restzeit { o["restzeit"] = .zahl(v) }
        if let v = u.fertigEtwa { o["fertig_etwa"] = .text(v) }
        if let v = u.laeuftSeit { o["laeuft_seit"] = .text(v) }
        if let v = u.naechsterFertig { o["naechster_fertig"] = .text(v) }
        if let v = u.jeTag { o["je_tag"] = .ganz(v) }
        if let v = u.gleichzeitig { o["gleichzeitig"] = .ganz(v) }
        if let v = u.platzGeschaetzt { o["platz_geschaetzt"] = .zahl(Double(v)) }
        // Server-Sitzung 33: Umwandler der letzten 15 Minuten, fehlt[] = fehlende Werkzeuge (ffmpeg)
        if let l = u.umwandler {
            o["umwandler"] = .liste(l.map { s in
                var x: [String: JSONWert] = ["name": .text(s.name), "zuletzt": .text(s.zuletzt), "arten": .liste(s.arten.map { .text($0.rawValue) }),
                                             "fehlt": .liste((s.fehlt ?? []).map(JSONWert.text))]
                if let p = s.umwandler {
                    x["programm"] = .text([p.name, p.version].compactMap { $0 }.joined(separator: " "))
                }
                return .objekt(x)
            })
        }
        if let h = UmwandlerText.ohneWerkzeugHinweis(u.umwandler) { o["hinweis"] = .text(h) }
        return .objekt(o)
    }

    func struktur(einstellungen e: Einstellungen) -> JSONWert {
        var o: [String: JSONWert] = ["umwandlung_reihenfolge": .text(e.umwandlungReihenfolge),
                                     "umwandlung_nachtfenster": e.umwandlungNachtfenster.map { .text($0) } ?? .null,
                                     "umwandlung_gleichzeitig": e.umwandlungGleichzeitig.map { .ganz($0) } ?? .null,
                                     "umwandlung_je_tag": e.umwandlungenJeTag.map { .ganz($0) } ?? .null,
                                     "herkunft": .objekt(e.herkunft.mapValues { .text($0) })]
        if let n = e.nachtfensterOffen { o["nachtfenster_offen"] = .bool(n) }
        return .objekt(o)
    }
}

/// Texte zum Umwandler (Vorschau, Uebersicht, Einstellungen); rein, damit die Steuerung dieselben liefert
enum UmwandlerText {
    /// "23:00-06:30" -> (von, bis, Stunden)
    static func fenster(_ s: String?) -> (von: String, bis: String, stunden: Double)? {
        guard let s else { return nil }
        let teile = s.split(separator: "-").map(String.init)
        guard teile.count == 2, let a = minuten(teile[0]), let b = minuten(teile[1]) else { return nil }
        let dauer = b > a ? b - a : b + 24 * 60 - a
        return (teile[0], teile[1], Double(dauer) / 60)
    }

    static func minuten(_ s: String) -> Int? {
        let t = s.split(separator: ":")
        guard t.count == 2, let h = Int(t[0]), let m = Int(t[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }

    static func uhrzeit(_ minuten: Int) -> String { String(format: "%02d:%02d", minuten / 60, minuten % 60) }

    /// Rechenzeit der Vorschau und, mit Nachtfenster oder Tagesgrenze, wie viele Naechte bzw. Tage
    static func schaetzung(dauer: Double, neu: Int, geschwindigkeit: Double?, nachtfenster: String?, gleichzeitig: Int?, jeTag: Int?)
        -> (rechenSekunden: Double?, naechte: Int?) {
        guard let g = geschwindigkeit, g > 0, dauer > 0 else {
            // Ohne Messung nur die Tagesgrenze
            if let j = jeTag, j > 0, neu > 0 { return (nil, Int((Double(neu) / Double(j)).rounded(.up))) }
            return (nil, nil)
        }
        let rechen = dauer / g
        let plaetze = Double(max(gleichzeitig ?? 1, 1))
        var tage: Int?
        if let f = fenster(nachtfenster), f.stunden > 0 {
            tage = Int((rechen / plaetze / (f.stunden * 3600)).rounded(.up))
        }
        if let j = jeTag, j > 0, neu > 0 {
            tage = max(tage ?? 0, Int((Double(neu) / Double(j)).rounded(.up)))
        }
        return (rechen, tage)
    }

    static func schaetzung(_ e: Einreihung, _ u: Auftragsuebersicht?) -> (rechenSekunden: Double?, naechte: Int?) {
        schaetzung(dauer: e.dauer, neu: e.neu, geschwindigkeit: u?.geschwindigkeit, nachtfenster: e.nachtfenster ?? u?.nachtfenster,
                   gleichzeitig: u?.gleichzeitig, jeTag: u?.jeTag)
    }

    static func stunden(_ s: Double) -> String {
        (s / 3600).formatted(.number.precision(.fractionLength(s >= 36000 ? 0 : 1)))
    }

    /// Zeilen der Vorschau, wie auf dem Bildschirm
    static func vorschauZeilen(_ e: Einreihung, _ u: Auftragsuebersicht?) -> [String] {
        var z: [String] = []
        if e.neu == 0 {
            z.append(String(localized: "Keine DVD wartet auf das Umwandeln."))
        } else {
            z.append(String(localized: "\(e.neu) DVD-Titel: \(e.filme) Filme, \(e.folgen) Folgen, \(stunden(e.dauer)) Stunden Film"))
        }
        let s = schaetzung(e, u)
        if e.neu > 0, let r = s.rechenSekunden, let g = u?.geschwindigkeit {
            let fach = g.formatted(.number.precision(.fractionLength(1)))
            z.append(String(localized: "Geschätzt \(stunden(r)) Stunden Rechenzeit (\(fach)-fache Echtzeit, gemessen am Server)"))
        } else if e.neu > 0 {
            z.append(String(localized: "Rechenzeit noch unbekannt: der Server hat noch keine Umwandlung fertig."))
        }
        if let f = fenster(e.nachtfenster ?? u?.nachtfenster) {
            if let n = s.naechte, e.neu > 0 {
                z.append(String(localized: "Umgewandelt wird nur im Nachtfenster \(f.von) bis \(f.bis), also etwa \(n) Nächte."))
            } else {
                z.append(String(localized: "Umgewandelt wird nur im Nachtfenster \(f.von) bis \(f.bis)."))
            }
        } else if let n = s.naechte, e.neu > 0 {
            z.append(String(localized: "Mit der Tagesgrenze etwa \(n) Tage."))
        }
        if e.uebrig > 0 {
            z.append(String(localized: "Danach bleiben \(e.uebrig); sie kommen beim nächsten Mal dran."))
        }
        return z
    }

    /// Uebersprungene je Grund: Text (uebersetzt, ohne Einzelwerte), Anzahl Eintraege, Folgen laut Sidecar
    static func uebersprungenGruppen(_ e: Einreihung) -> [(code: String, text: String, anzahl: Int, folgen: Int)] {
        var g: [String: (text: String, anzahl: Int, folgen: Int)] = [:]
        var reihe: [String] = []
        for u in e.uebersprungen ?? [] {
            let code = u.grundCode ?? "sonstige"
            if g[code] == nil {
                reihe.append(code)
                g[code] = (grundText(code, sonst: u.grund), 0, 0)
            }
            g[code]!.anzahl += 1
            g[code]!.folgen += u.folgen ?? 0
        }
        return reihe.map { ($0, g[$0]!.text, g[$0]!.anzahl, g[$0]!.folgen) }
    }

    /// Kurzer Grund fuer die Gruppe (ohne Werte wie Auftrag oder Pfad)
    static func grundText(_ code: String, sonst: String) -> String {
        switch code {
        case "schon_umgewandelt": String(localized: "Schon umgewandelt")
        case "uebersprungen_auftrag_offen": String(localized: "Auftrag schon offen")
        case "video_umwandeln_nur_dvd": String(localized: "MPEG-2 außerhalb eines DVD-Abbilds")
        case "uebersprungen_technik_fehlt": String(localized: "Abbild nicht gelesen, Video unbekannt")
        case "uebersprungen_gleiche_datei": String(localized: "Gleiche Datei wie ein anderes Abbild")
        case "uebersprungen_nicht_gelesen": String(localized: "Abbild ohne Fassung im Katalog")
        case "uebersprungen_abbild_fehlt": String(localized: "Abbild fehlt, nur die Sidecar ist da")
        default: ServerMeldung.text(code, nil, sonst: sonst)
        }
    }

    /// Eine Zeile je Uebersprungenem: Titel bzw. Pfad und Grund
    static func uebersprungenZeile(_ u: Einreihung.Uebersprungen) -> (name: String, grund: String) {
        let name = u.pfad ?? u.titelId ?? "–"
        return (u.folgen.map { String(localized: "\(name) (\($0) Folgen)") } ?? name,
                ServerMeldung.text(u.grundCode, u.grundWerte, sonst: u.grund))
    }

    static func ergebnis(_ e: Einreihung) -> String {
        ServerMeldung.text(e.meldungCode, e.meldungWerte, sonst: e.meldung)
    }

    static func zeitpunkt(_ iso: String) -> String? {
        guard let d = ServerVerbindung.zeitpunkt(iso) else { return nil }
        let heute = Calendar.current.isDateInToday(d), morgen = Calendar.current.isDateInTomorrow(d)
        let uhr = d.formatted(date: .omitted, time: .shortened)
        if heute { return String(localized: "heute \(uhr)") }
        if morgen { return String(localized: "morgen \(uhr)") }
        return d.formatted(date: .abbreviated, time: .shortened)
    }

    static func bytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    /// Zeilen der Uebersicht
    static func uebersichtZeilen(_ u: Auftragsuebersicht) -> [String] {
        var z: [String] = []
        let wartet = u.video["wartet"] ?? 0, laeuft = u.video["laeuft"] ?? 0, fertig = u.video["fertig"] ?? 0
        z.append(String(localized: "\(wartet) warten, \(laeuft) laufen, \(fertig) fertig (\(stunden(u.filmSekunden)) Stunden Film offen)"))
        if wartet > 0 || laeuft > 0 {
            if let s = u.naechsterStart.flatMap(zeitpunkt), wartet > 0 {
                let grund: String? = switch u.wartetAuf {
                case "nachtfenster": String(localized: "wartet auf das Nachtfenster")
                case "gleichzeitig": String(localized: "wartet, bis ein Umwandler frei ist")
                case "tagesgrenze": String(localized: "Tagesgrenze erreicht")
                default: nil
                }
                z.append(grund.map { String(localized: "Nächster Start \(s) (\($0))") } ?? String(localized: "Nächster Start \(s)"))
            }
            // Server-Sitzung 22: Beginn der am laengsten laufenden Umwandlung, Ende der naechsten
            if laeuft > 0, let s = u.laeuftSeit.flatMap(zeitpunkt) { z.append(String(localized: "Umwandlung läuft seit \(s)")) }
            if laeuft > 0, let f = u.naechsterFertig.flatMap(zeitpunkt) { z.append(String(localized: "Nächste fertig etwa \(f)")) }
            if let r = u.restzeit, let g = u.geschwindigkeit {
                z.append(String(localized: "Noch \(stunden(r)) Stunden Rechenzeit bei \(g.formatted(.number.precision(.fractionLength(1))))-facher Echtzeit"))
            }
            if let f = u.fertigEtwa.flatMap(zeitpunkt) { z.append(String(localized: "Voraussichtlich fertig \(f)")) }
        }
        if let f = fenster(u.nachtfenster) {
            z.append(u.nachtfensterOffen == true ? String(localized: "Nachtfenster \(f.von) bis \(f.bis), gerade offen")
                                                 : String(localized: "Nachtfenster \(f.von) bis \(f.bis)"))
        }
        if let j = u.jeTag { z.append(String(localized: "Heute begonnen: \(u.heuteBegonnen) von höchstens \(j)")) }
        var platz = String(localized: "Ergebnisse belegen \(bytes(u.belegt))")
        if let p = u.platzGeschaetzt, p > 0 { platz += ", " + String(localized: "offene brauchen etwa \(bytes(p))") }
        if let frei = u.frei.map(\.frei).min() { platz += ", " + String(localized: "frei \(bytes(frei))") }
        z.append(platz)
        z += umwandlerZeilen(u.umwandler)
        return z
    }

    /// Je Umwandler der letzten 15 Minuten eine Zeile (Server-Sitzung 33): "Umwandler „pi“ (filmhort-umwandler 0.3.0),
    /// zuletzt heute 14:02" und, wenn ihm ein Werkzeug fehlt, "fehlt ffmpeg". Leer, wenn der Server keine nennt.
    static func umwandlerZeilen(_ l: [Umwandlerstand]?) -> [String] {
        (l ?? []).map { s in
            let programm = [s.umwandler?.name, s.umwandler?.version].compactMap { $0 }.joined(separator: " ")
            let wer = programm.isEmpty ? String(localized: "Umwandler „\(s.name)“") : String(localized: "Umwandler „\(s.name)“ (\(programm))")
            var z = zeitpunkt(s.zuletzt).map { String(localized: "\(wer), zuletzt \($0)") } ?? wer
            if let f = s.fehlt, !f.isEmpty { z += " – " + String(localized: "fehlt \(f.joined(separator: ", "))") }
            return z
        }
    }

    /// Hinweis, warum nichts umgewandelt wird (Server-Sitzung 33, `umwandler_ohne_werkzeug`): nil, wenn keinem Umwandler
    /// etwas fehlt oder der Server das Feld nicht kennt.
    static func ohneWerkzeugHinweis(_ l: [Umwandlerstand]?) -> String? {
        let ohne = (l ?? []).filter { !($0.fehlt ?? []).isEmpty }
        guard !ohne.isEmpty else { return nil }
        // Nur tesseract (Server-Sitzung 46): die anderen Arten laufen, nur Untertitel erkennen nicht
        if ohne.allSatisfy({ $0.fehlt == ["tesseract"] && !$0.arten.isEmpty }) {
            let namen = ohne.map { "„\($0.name)“" }.joined(separator: ", ")
            return String(localized: "Dem Umwandler \(namen) fehlt tesseract. Umwandeln geht; Untertitel werden erst erkannt, wenn tesseract auf dem Rechner des Umwandlers installiert ist.")
        }
        let werkzeuge = Set(ohne.flatMap { $0.fehlt ?? [] }).sorted().joined(separator: ", ")
        let namen = ohne.map { "„\($0.name)“" }.joined(separator: ", ")
        return String(localized: "Dem Umwandler \(namen) fehlt \(werkzeuge). Abspielen geht; Ton, DVDs und Vorschaubilder werden erst umgewandelt, wenn \(werkzeuge) auf dem Server installiert ist.")
    }

    static func reihenfolge(_ r: String) -> String {
        switch r {
        case "weiterschauen": String(localized: "Angefangene zuerst")
        case "angelegt": String(localized: "Nach Anlage")
        default: r
        }
    }

    static func einstellungenKurz(_ e: Einstellungen) -> String {
        "fenster \(e.umwandlungNachtfenster ?? "-") reihenfolge \(e.umwandlungReihenfolge) gleichzeitig \(e.umwandlungGleichzeitig.map(String.init) ?? "-") "
            + "je_tag \(e.umwandlungenJeTag.map(String.init) ?? "-")"
    }
}

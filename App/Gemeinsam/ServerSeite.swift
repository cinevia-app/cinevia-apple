import FilmhortProtokoll
import FilmhortSteuerung
import Foundation
import SwiftUI

// Einstellungen ▸ Server-Stand (Auftrag Engine 12, Punkt 2): Version und Last des Servers (`GET /server` mit `last`),
// taegliche Sicherung (`sicherung_taeglich` setzen mit Recht `verwalten`, `sicherung_letzte`), Quellen mit Dateizahl,
// Erreichbarkeit und verwaisten Sidecars (`GET /quellen`, `GET /quellen/{id}`). Aufraeumen zeigt zuerst nur die Vorschau
// (`POST /quellen/{id}/aufraeumen?probe=1`); ausfuehren erst nach Bestaetigung und nur mit Recht `pflegen` (verschiebt
// Sidecars nach `.verwaist/`, loescht nichts).

/// Last des Servers als Ampel: ruhig, belastet, ueberlastet
enum LastAmpel: String {
    case ruhig, belastet, ueberlastet, unbekannt

    /// Ueberlastet wie `ServerLastWaechter.bewerte` (iowait ab 40 %, Last je Kern ab 2, Katalog ab 3 s), belastet ab der
    /// Haelfte davon
    static func bewerte(_ l: Last?) -> (LastAmpel, String?) {
        guard let l else { return (.unbekannt, nil) }
        if let g = ServerLastWaechter.bewerte(l) { return (.ueberlastet, g) }
        if let io = l.iowaitProzent, io >= 20 { return (.belastet, String(format: "iowait %.0f %%", io)) }
        if let la = l.loadavg?.first, let k = l.kerne, k > 0, la / Double(k) >= 1 {
            return (.belastet, String(format: "Load %.1f bei %d Kernen", la, k))
        }
        if let ms = l.katalogMs, ms >= 1500 { return (.belastet, "Katalog \(ms) ms") }
        return (.ruhig, nil)
    }

    var text: String {
        switch self {
        case .ruhig: String(localized: "Ruhig")
        case .belastet: String(localized: "Belastet")
        case .ueberlastet: String(localized: "Überlastet")
        case .unbekannt: String(localized: "Unbekannt")
        }
    }

    var farbe: Color {
        switch self {
        case .ruhig: .erfolg
        case .belastet: .warnung
        case .ueberlastet: .fehler
        case .unbekannt: .nebentext
        }
    }
}

@Observable @MainActor
final class ServerSeiteLager {
    enum Stand: String { case unbekannt, da, fehler, nicht_unterstuetzt, kein_zugriff }

    /// Seite offen (Einstellungen ▸ Server-Stand)
    var offen = false
    private(set) var auskunft: ServerAuskunft?
    /// Neuere Operationen, die dieser Server kann (ServerFaehigkeiten.swift): nur die bietet die Seite an
    private(set) var faehigkeiten: ServerFaehigkeiten = .unbekannt
    /// `GET /gesundheit` (Server ab 0.2.0): `gruende`, wenn der Server eingeschraenkt ist (Platz, Absturz, Umwandler ohne
    /// ffmpeg); nil bei aelteren Servern oder solange nicht gelesen
    private(set) var gesundheit: Gesundheit?
    private(set) var stand: Stand = .unbekannt
    private(set) var meldung: String?
    private(set) var abgefragt: Date?
    private(set) var quellen: [Quelle] = []
    private(set) var quellenStand: Stand = .unbekannt
    private(set) var quellenMeldung: String?
    /// `GET /quellen/{id}` mit `verwaiste_sidecars`, je Quelle
    private(set) var einzeln: [String: Quelle] = [:]
    /// Vorschau des Aufraeumens je Quelle (`?probe=1`) bzw. Ergebnis nach dem Ausfuehren
    private(set) var aufraeumen: [String: Aufraeumen] = [:]
    private(set) var aufraeumenMeldung: [String: String] = [:]
    private(set) var arbeitet: String?
    /// Meldung zur Sicherung (Server-Meldung `uhrzeit_format`, fehlendes Recht)
    private(set) var sicherungMeldung: String?
    /// Dateien je Quelle (`GET /quellen/{id}/inhalt`, Recht `verwalten`), nur fuer aufgeklappte Quellen
    private(set) var inhalt: [String: Inhalt] = [:]
    /// Quellen, deren Links aufgeklappt sind (`Quelle.links`, Server ab 1d90169; aus `GET /quellen`, keine Anfrage)
    private(set) var linksOffen: Set<String> = []
    /// Einlesen je Quelle (`POST /quellen/{id}/scannen`, Recht `pflegen`): der Auftrag, bis er fertig ist, und danach
    private(set) var scan: [String: Auftrag] = [:]
    /// "mit Prüfsummen" je Quelle (wie in der Web-Verwaltung): der naechste Scan rechnet danach SHA-256 fuer die Dateien
    /// ohne Summe (`ScanAnfrage.pruefsummen`); gilt nur in dieser Ansicht, nicht gespeichert
    var mitPruefsummen: [String: Bool] = [:]
    /// Abbrechen laeuft bzw. scheiterte (DELETE /auftraege/{id})
    private(set) var abbrechen: [String: Bool] = [:]
    private(set) var scanMeldung: [String: String] = [:]
    private var scanVerfolgen: [String: Task<Void, Never>] = [:]
    /// Selbstaktualisierung des Servers (`GET /aktualisierung`, Recht `verwalten`; ServerAktualisierung.swift)
    var aktualisierung: Aktualisierung?
    var aktualisierungStand: Stand = .unbekannt
    var aktualisierungMeldung: String?
    var aktualisierungArbeitet = false
    /// Waehrend des Neustarts nicht erreichbar (seit wann), damit die Seite "startet neu" statt eines Fehlers zeigt
    var aktualisierungNeustartSeit: Date?
    /// Der Server hat das Einspielen abgelehnt oder beendet, weil noch eine Wiedergabe laeuft (`409 stream_laeuft`,
    /// `grund: stream_laeuft`): die Seite fragt, ob trotzdem eingespielt werden soll (`trotz_stream`)
    var aktualisierungStreamRueckfrage = false
    @ObservationIgnored var aktualisierungVerfolgen: Task<Void, Never>?

    func leeren() {
        auskunft = nil; gesundheit = nil; stand = .unbekannt; meldung = nil; abgefragt = nil; faehigkeiten = .unbekannt
        befunde = [:]; anlegenMeldung = nil
        quellen = []; quellenStand = .unbekannt; quellenMeldung = nil; einzeln = [:]; aufraeumen = [:]; aufraeumenMeldung = [:]
        sicherungMeldung = nil
        inhalt = [:]; scan = [:]; scanMeldung = [:]; linksOffen = []
        for t in scanVerfolgen.values { t.cancel() }
        scanVerfolgen = [:]
        aktualisierung = nil; aktualisierungStand = .unbekannt; aktualisierungMeldung = nil; aktualisierungArbeitet = false
        aktualisierungNeustartSeit = nil
        aktualisierungStreamRueckfrage = false
        aktualisierungVerfolgen?.cancel(); aktualisierungVerfolgen = nil
    }

    /// Alles fuer die Seite: Server, Quellen (je eine Anfrage, dazu je Quelle die verwaisten Sidecars), Einstellungen
    func lade(_ server: ServerVerbindung, umwandler: UmwandlerLager) async {
        await ladeServer(server)
        await ladeGesundheit(server)
        // Umwandler ohne ffmpeg: die Uebersicht nennt ihn beim Namen (Auftragsuebersicht.umwandler)
        if gruende.contains(.umwandlerOhneWerkzeug) { await umwandler.ladeUebersicht(server) }
        await ladeAktualisierung(server)
        await ladeQuellen(server)
        if server.darfVerwalten != false { await umwandler.ladeEinstellungen(server) }
    }

    func ladeServer(_ server: ServerVerbindung) async {
        guard let c = server.client else { return }
        do {
            let roh = try await c.sende("GET", "/server").daten
            let a = try JSONDecoder().decode(ServerAuskunft.self, from: roh)
            auskunft = a
            faehigkeitenMerken(ServerFaehigkeiten(a, faehigkeiten: ServerFaehigkeiten.feld(roh)))
            stand = .da
            // Kennung fuer die Schluessel je Server (Eintraege von vor der Serverwahl ziehen dann um)
            if let e = server.eingetragen {
                server.merkeAuskunft(a, adresse: e.adresse)
                if let k = server.schluessel { VerbindungsWaechter.merkeFaehigkeit(a, schluessel: k) }
            }
            meldung = nil
            abgefragt = Date()
        } catch {
            if auskunft == nil { stand = .fehler }
            meldung = Fehlertext.anzeige(error)
        }
    }

    /// Neue Selbstauskunft: was aus einem 404 gelernt ist, bleibt, solange der Server keine Liste fuehrt (nennt er die
    /// Operation in seiner Liste, gilt die Liste)
    private func faehigkeitenMerken(_ neu: ServerFaehigkeiten) {
        var f = neu
        if f.herkunft != .liste { for o in faehigkeiten.gelernt { f.nichtVorhanden(o) } }
        if f != faehigkeiten { faehigkeiten = f }
    }

    /// Eine angebotene Operation antwortete mit 404: fuer diesen Server ausblenden (keine Fehlermeldung)
    func nichtVorhanden(_ o: ServerFaehigkeiten.Operation) { faehigkeiten.nichtVorhanden(o) }

    /// `GET /gesundheit` fuer die Gruende (Server-Sitzung 31, 33). Fehler und 404 (aeltere Server) lassen den letzten
    /// Stand stehen; die Seite zeigt dann keinen Hinweis.
    func ladeGesundheit(_ server: ServerVerbindung) async {
        guard let c = server.client else { return }
        if let g = try? await c.json(Gesundheit.self, "GET", "/gesundheit") { gesundheit = g }
    }

    /// Gruende aus `GET /gesundheit`, leer bei `ok`
    var gruende: [GesundheitGrund] { gesundheit?.gruende ?? [] }

    func ladeQuellen(_ server: ServerVerbindung) async {
        guard server.gekoppelt, let c = server.client else { return }
        struct Liste: Decodable { var eintraege: [Quelle] }
        do {
            quellen = try await c.json(Liste.self, "GET", "/quellen").eintraege
            quellenStand = .da
            quellenMeldung = nil
        } catch let f as SteuerFehler where f.status == 404 {
            quellenStand = .nicht_unterstuetzt
            return
        } catch {
            if quellen.isEmpty { quellenStand = .fehler }
            quellenMeldung = Fehlertext.anzeige(error)
            return
        }
        // Verwaiste Sidecars je Quelle (hoechstens 20 Quellen, nacheinander: Anfragegrenze)
        for q in quellen.prefix(20) {
            if let e = try? await c.json(Quelle.self, "GET", "/quellen/\(ServerVerbindung.pfadteil(q.id))") { einzeln[q.id] = e }
        }
    }

    func verwaist(_ id: String) -> [VerwaisteSidecar]? { einzeln[id]?.verwaisteSidecars }

    /// Dateien, die der Server nicht lesen darf (`Quelle.nicht_lesbar`, Server-Sitzung 65, aus `GET /quellen`); nil bei 0
    /// oder ohne das Feld (Server davor)
    static func nichtLesbar(_ l: ServerSeiteLager, _ q: Quelle) -> Int? {
        let n = q.nichtLesbar ?? l.einzeln[q.id]?.nichtLesbar ?? 0
        return n > 0 ? n : nil
    }

    /// Zahl und kurzer Hinweis auf die Rechte (Betriebsanleitung des Servers, "Rechte der Quellen")
    static func nichtLesbarText(_ n: Int) -> String {
        String(localized: "\(n) Dateien für den Server nicht lesbar: Der Dienst braucht Leserecht auf jeder Datei (Betriebsanleitung, „Rechte der Quellen“).")
    }

    /// Vorschau: was Aufraeumen taete (`?probe=1`, Recht `pflegen`), aendert nichts
    func vorschau(_ id: String, _ server: ServerVerbindung) async throws -> Aufraeumen {
        try await aufraeumen(id, probe: true, server)
    }

    /// Ausfuehren: nur nach Bestaetigung in der Oberflaeche und mit Recht `pflegen`
    func ausfuehren(_ id: String, _ server: ServerVerbindung) async throws -> Aufraeumen {
        let a = try await aufraeumen(id, probe: false, server)
        await ladeQuellen(server)
        return a
    }

    private func aufraeumen(_ id: String, probe: Bool, _ server: ServerVerbindung) async throws -> Aufraeumen {
        guard server.gekoppelt, let c = server.client else { throw SteuerFehler("kein_server", "Kein gekoppelter Server.", status: 409) }
        arbeitet = id
        defer { arbeitet = nil }
        do {
            let pfad = "/quellen/\(ServerVerbindung.pfadteil(id))/aufraeumen"
            let a = try await c.json(Aufraeumen.self, "POST", pfad, abfrage: probe ? [URLQueryItem(name: "probe", value: "1")] : [])
            aufraeumen[id] = a
            aufraeumenMeldung[id] = nil
            return a
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "pflegen")
            let g = SteuerFehler("kein_zugriff", "Aufraeumen braucht das Recht pflegen (\(f.meldung)).", status: 403, serverMeldung: f.serverMeldung,
                                 anzeige: String(localized: "Aufräumen braucht das Recht pflegen."))
            aufraeumenMeldung[id] = Fehlertext.anzeige(g)
            throw g
        } catch {
            aufraeumenMeldung[id] = Fehlertext.anzeige(error)
            throw error
        }
    }

    // MARK: Dateien der Quelle (wie "Inhalt" der Web-Verwaltung)

    enum InhaltFilter: String, CaseIterable, Sendable {
        case alle, ohne_sidecar, verwaist, video, abbild

        var abfrage: [URLQueryItem] {
            switch self {
            case .alle: []
            case .ohne_sidecar: [URLQueryItem(name: "sidecar", value: "fehlt")]
            case .verwaist: [URLQueryItem(name: "sidecar", value: "verwaist")]
            case .video: [URLQueryItem(name: "medienart", value: "video")]
            case .abbild: [URLQueryItem(name: "medienart", value: "abbild")]
            }
        }

        var text: String {
            switch self {
            case .alle: String(localized: "Alle Dateien")
            case .ohne_sidecar: String(localized: "Ohne Sidecar")
            case .verwaist: String(localized: "Verwaiste Sidecars")
            case .video: String(localized: "Videos")
            case .abbild: String(localized: "Abbilder")
            }
        }

        var naechster: InhaltFilter {
            let a = Self.allCases
            return a[(a.firstIndex(of: self)! + 1) % a.count]
        }
    }

    struct Inhalt: Sendable {
        var filter: InhaltFilter = .alle
        var eintraege: [Quelleneintrag] = []
        var weiter: String?
        var laedt = false
        var geladen = false
        var meldung: String?
    }

    static let inhaltSeite = 50

    /// Dateiliste laden: neu (mit Filter) oder die naechste Seite ("Mehr")
    func ladeInhalt(_ id: String, filter: InhaltFilter? = nil, mehr: Bool = false, _ server: ServerVerbindung) async {
        guard server.gekoppelt, let c = server.client else { return }
        var i = inhalt[id] ?? Inhalt()
        if let filter, filter != i.filter { i = Inhalt(filter: filter) }
        if mehr, i.weiter == nil { return }
        if !mehr { i.weiter = nil }
        i.laedt = true
        inhalt[id] = i
        var abfrage = i.filter.abfrage + [URLQueryItem(name: "limit", value: String(Self.inhaltSeite))]
        if mehr, let w = i.weiter { abfrage.append(URLQueryItem(name: "nach", value: w)) }
        do {
            let l = try await c.json(Quelleninhalt.self, "GET", "/quellen/\(ServerVerbindung.pfadteil(id))/inhalt", abfrage: abfrage)
            // Filter inzwischen gewechselt: diese Antwort nicht mehr
            guard inhalt[id]?.filter == i.filter else { return }
            i.eintraege = mehr ? i.eintraege + l.eintraege : l.eintraege
            i.weiter = l.weiter
            i.geladen = true
            i.meldung = nil
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "verwalten")
            i.meldung = String(localized: "Die Dateiliste braucht das Recht verwalten.")
        } catch {
            i.meldung = Fehlertext.anzeige(error)
        }
        i.laedt = false
        if inhalt[id]?.filter == i.filter { inhalt[id] = i }
    }

    func inhaltSchliessen(_ id: String) { inhalt[id] = nil }

    // MARK: Befunde der Quelle (Server 51709bd, `GET /quellen/{id}/befunde`, Recht verwalten)

    /// Nur lesen: was zu den verwaisten Sidecars passt und was der Server vorschlaegt. Ausgeloest wird hier nichts; der
    /// einzige Weg zu einer Aenderung bleibt Aufraeumen mit Vorschau und Rueckfrage (Recht pflegen).
    struct Befunde: Sendable {
        var daten: Quellenbefunde?
        var laedt = false
        var meldung: String?
    }

    private(set) var befunde: [String: Befunde] = [:]

    func ladeBefunde(_ id: String, _ server: ServerVerbindung) async {
        guard server.gekoppelt, let c = server.client, faehigkeiten.kann(.befunde) else { return }
        var b = befunde[id] ?? Befunde()
        b.laedt = true
        befunde[id] = b
        do {
            b.daten = try await c.json(Quellenbefunde.self, "GET", "/quellen/\(ServerVerbindung.pfadteil(id))/befunde")
            b.meldung = nil
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "verwalten")
            b.meldung = String(localized: "Die Befunde brauchen das Recht verwalten.")
        } catch let f as SteuerFehler where ServerFaehigkeiten.routeUnbekannt(f) {
            // Route unbekannt (aelterer Server, obwohl angeboten): ausblenden statt Fehler; eine Quelle, die es nicht
            // (mehr) gibt, kommt als 404 mit Meldung des Servers und bleibt ein Fehler
            nichtVorhanden(.befunde)
            befunde[id] = nil
            return
        } catch {
            b.meldung = Fehlertext.anzeige(error)
        }
        b.laedt = false
        if befunde[id] != nil { befunde[id] = b }
    }

    func befundeSchliessen(_ id: String) { befunde[id] = nil }

    /// Fuer `quelle_befunde_lesen` und `quellen_lesen` (befunde, wenn auf dem Bildschirm offen)
    func befundeJSON(_ id: String) -> JSONWert {
        guard let b = befunde[id] else { return .null }
        var o: [String: JSONWert] = ["quelle_id": .text(id), "stand": .text(b.laedt ? "laedt" : b.daten == nil ? "fehler" : "da")]
        if let m = b.meldung { o["meldung"] = .text(m) }
        guard let d = b.daten else { o["befunde"] = .liste([]); return .objekt(o) }
        o["gelesen_am"] = .text(d.gelesenAm)
        o["abbild_fehlt"] = .ganz(d.abbildFehlt)
        o["sidecar_verwaist"] = .ganz(d.sidecarVerwaist)
        o["titel_im_katalog"] = .ganz(d.titelImKatalog)
        o["mit_kandidat"] = .ganz(d.mitKandidat)
        o["vorschlaege"] = .objekt(d.vorschlaege.mapValues(JSONWert.ganz))
        o["text"] = .text(Self.befundeText(d))
        o["befunde"] = .liste(d.befunde.map { e in
            var x: [String: JSONWert] = ["pfad": .text(e.pfad), "grund": .text(e.grund), "kandidaten": .ganz(e.kandidaten),
                                         "vorschlag": .text(e.vorschlag), "vorschlag_text": .text(e.vorschlagText),
                                         "vorschlag_anzeige": .text(Self.vorschlagText(e)), "text": .text(Self.befundText(e))]
            x["art"] = e.art.map { .text($0.rawValue) } ?? .null
            x["groesse"] = e.groesse.map { .ganz(Int($0)) } ?? .null
            x["fehlt_seit"] = e.fehltSeit.map(JSONWert.text) ?? .null
            x["titel"] = .liste(e.titel.map { t in
                ["id": .text(t.id), "titel": .text(t.titel), "jahr": t.jahr.map(JSONWert.ganz) ?? .null, "im_katalog": .bool(t.imKatalog)]
            })
            if let k = e.kandidat {
                x["kandidat"] = ["quelle_id": .text(k.quelleId), "pfad": .text(k.pfad), "groesse": .ganz(Int(k.groesse)),
                                 "passt": .text(k.passt), "datei_ids": .liste((k.dateiIds ?? []).map(JSONWert.text))]
            }
            x["vorschlag_code"] = e.vorschlagCode.map(JSONWert.text) ?? .null
            if let w = e.vorschlagWerte { x["vorschlag_werte"] = .objekt(w) }
            return .objekt(x)
        })
        return .objekt(o)
    }

    /// Zaehler wie die Kopfzeile der Web-Verwaltung: fehlende Dateien, verwaiste Sidecars, Titel im Katalog, mit Kandidat
    static func befundeText(_ q: Quellenbefunde) -> String {
        if q.befunde.isEmpty { return String(localized: "Keine Befunde") }
        var t: [String] = []
        if q.abbildFehlt > 0 { t.append(String(localized: "\(q.abbildFehlt) Dateien fehlen")) }
        if q.sidecarVerwaist > 0 { t.append(String(localized: "\(q.sidecarVerwaist) Sidecars ohne Titel")) }
        t.append(String(localized: "\(q.titelImKatalog) Titel im Katalog betroffen"))
        t.append(String(localized: "\(q.mitKandidat) mit Kandidat"))
        return t.joined(separator: " · ")
    }

    /// Vorschlaege mit Anzahl, in fester Reihenfolge
    static func vorschlaegeText(_ q: Quellenbefunde) -> String {
        Quellenbefund.vorschlagWerte.compactMap { v in q.vorschlaege[v].map { "\($0) × \(vorschlagName(v))" } }
            .joined(separator: " · ")
    }

    static func vorschlagName(_ v: String) -> String {
        switch v {
        case "verschieben": String(localized: "zurückverschieben")
        case "neu_rechnen": String(localized: "Prüfsumme vergleichen")
        case "behalten": String(localized: "behalten")
        case "sidecar_verwaisen": String(localized: "Sidecar aufräumen")
        default: v
        }
    }

    static func befundGrundText(_ g: String) -> String {
        switch g {
        case "sidecar_verwaist": String(localized: "Sidecar verwaist, kein Titel im Katalog")
        default: grundText(g)
        }
    }

    static func passtText(_ p: String) -> String {
        switch p {
        case "name_und_groesse": String(localized: "Name und Größe")
        case "name": String(localized: "Name")
        case "groesse": String(localized: "Größe")
        default: p
        }
    }

    /// Kandidat: wo die Datei liegen koennte (Quelle:Pfad), woran sie passt, wie viele weitere
    static func kandidatText(_ b: Quellenbefund) -> String? {
        guard let k = b.kandidat else { return nil }
        var t = String(localized: "Kandidat \(k.quelleId):\(k.pfad) (passt nach \(passtText(k.passt)))")
        if b.kandidaten > 1 { t += " · " + String(localized: "\(b.kandidaten - 1) weitere") }
        return t
    }

    /// Vorschlag des Servers in der Sprache der App (`befund_*`); `passt` als Wort statt Code
    static func vorschlagText(_ b: Quellenbefund) -> String {
        var w = b.vorschlagWerte
        if let p = w?["passt"]?.text { w?["passt"] = .text(passtText(p)) }
        return ServerMeldung.text(b.vorschlagCode, w, sonst: b.vorschlagText, vertrauen: true)
    }

    /// Eine Zeile je Befund: Grund · Titel · Kandidat
    static func befundText(_ b: Quellenbefund) -> String {
        var t = [befundGrundText(b.grund)]
        if !b.titel.isEmpty { t.append(b.titel.map { "\($0.titel)\($0.jahr.map { " (\($0))" } ?? "")" }.joined(separator: ", ")) }
        if let g = b.groesse { t.append(UmwandlerText.bytes(g)) }
        if let k = kandidatText(b) { t.append(k) } else { t.append(String(localized: "kein Kandidat")) }
        return t.joined(separator: " · ")
    }

    // MARK: Quelle hinzufuegen (`POST /quellen`, Recht verwalten)

    /// Ordner am Server als Quelle aufnehmen; nur auf dem Bildschirm (nicht ueber die Steuerung: den Ordner waehlt der
    /// Betreiber). Der Server lehnt `/`, Systemordner und sein Datenverzeichnis ab (`400 quelle_gesperrt`), einen Ordner in
    /// oder ueber einer Quelle mit `409 quelle_ueberschneidung`.
    var neuerOrdner = ""
    private(set) var anlegenLaeuft = false
    private(set) var anlegenMeldung: String?
    private(set) var anlegenFehler = false

    func quelleAnlegen(_ server: ServerVerbindung) async {
        let pfad = neuerOrdner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard server.gekoppelt, let c = server.client, !pfad.isEmpty, faehigkeiten.kann(.quellenLaufzeit) else { return }
        guard pfad.hasPrefix("/") else {
            anlegenFehler = true
            anlegenMeldung = String(localized: "Bitte einen vollständigen Ordner des Servers angeben, beginnend mit /.")
            return
        }
        struct Anlage: Encodable { var pfad: String }
        anlegenLaeuft = true
        defer { anlegenLaeuft = false }
        do {
            let q = try await c.json(Quelle.self, "POST", "/quellen", koerper: Anlage(pfad: pfad))
            anlegenFehler = false
            anlegenMeldung = String(localized: "\(q.name) aufgenommen, wird eingelesen.")
            neuerOrdner = ""
            await ladeQuellen(server)
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "verwalten")
            anlegenFehler = true
            anlegenMeldung = String(localized: "Eine Quelle anlegen braucht das Recht verwalten.")
        } catch let f as SteuerFehler where ServerFaehigkeiten.routeUnbekannt(f) {
            // Server ohne Quellen zur Laufzeit: Formular ausblenden
            nichtVorhanden(.quellenLaufzeit)
            anlegenMeldung = nil
        } catch {
            anlegenFehler = true
            anlegenMeldung = Fehlertext.anzeige(error)
        }
    }

    /// Eine Zeile wie in der Web-Verwaltung: Art · Groesse · Fassungen oder "keinem Titel zugeordnet" · Sidecar · Grund
    static func inhaltText(_ e: Quelleneintrag) -> (text: String, warnung: Bool) {
        let medien = e.medienart.rawValue == "video" || e.medienart.rawValue == "abbild"
        let zugeordnet = (e.dateiIds ?? []).isEmpty ? nil : e.dateiIds!.joined(separator: ", ")
        var t = [medienartText(e.medienart.rawValue), UmwandlerText.bytes(e.groesse)]
        if let z = zugeordnet { t.append(z) } else if medien { t.append(String(localized: "keinem Titel zugeordnet")) }
        if let s = e.sidecar { t.append(sidecarText(s)) }
        if let g = e.verfuegbarGrund { t.append(grundText(g)) }
        if let h = summeText(e.sha256) { t.append(h) }
        return (t.joined(separator: " · "), e.sidecar == "verwaist" || e.verfuegbarGrund != nil || (medien && zugeordnet == nil))
    }

    static func medienartText(_ m: String) -> String {
        switch m {
        case "video": String(localized: "Video")
        case "abbild": String(localized: "Abbild")
        case "ton": String(localized: "Ton")
        case "untertitel": String(localized: "Untertitel")
        case "sonstige": String(localized: "Sonstige")
        default: m
        }
    }

    static func sidecarText(_ s: String) -> String {
        switch s {
        case "vorhanden": String(localized: "Sidecar da")
        case "fehlt": String(localized: "ohne Sidecar")
        case "verwaist": String(localized: "verwaist (Datei fehlt)")
        default: s
        }
    }

    static func grundText(_ g: String) -> String {
        switch g {
        case "abbild_fehlt": String(localized: "Titel nicht abspielbar: Datei fehlt")
        case "wird_kopiert": String(localized: "wird noch kopiert")
        case "quelle_nicht_erreichbar": String(localized: "Quelle nicht erreichbar")
        default: g
        }
    }

    // MARK: Einlesen

    static func scanOffen(_ a: Auftrag) -> Bool { a.status == .wartet || a.status == .laeuft }

    /// Abstand der Abfragen, solange der Scan laeuft (die Web-Verwaltung fragt jede Sekunde; der Pi liest dabei ein)
    static let scanTakt: Duration = .seconds(2)

    /// "Jetzt einlesen": Scan-Auftrag anlegen und verfolgen; laeuft schon einer (409 `scan_laeuft`), diesen verfolgen.
    /// Nur aus der Oberflaeche (Recht `pflegen`).
    func scannen(_ id: String, _ server: ServerVerbindung) async {
        guard server.gekoppelt, let c = server.client else { return }
        if let a = scan[id], Self.scanOffen(a) { return }
        scanMeldung[id] = nil
        do {
            // Mit Pruefsummen: der Server rechnet nach dem Einlesen SHA-256 (Fortschritt nach Bytes, ausserhalb des
            // Nachtfensters wartet er, `scan_pruefsummen_wartet`)
            let a = try await c.json(Auftrag.self, "POST", "/quellen/\(ServerVerbindung.pfadteil(id))/scannen",
                                     koerper: ScanAnfrage(pruefsummen: mitPruefsummen[id] == true ? true : nil))
            scan[id] = a
        } catch let f as SteuerFehler where f.status == 409 {
            guard let laufend = f.serverMeldung?.werte["auftrag_id"]?.text else {
                scanMeldung[id] = Fehlertext.anzeige(f)
                return
            }
            Startargumente.log("SCAN \(id): laeuft schon (\(laufend)), verfolge ihn")
            do {
                scan[id] = try await c.json(Auftrag.self, "GET", "/auftraege/\(ServerVerbindung.pfadteil(laufend))")
            } catch {
                scanMeldung[id] = Fehlertext.anzeige(error)
                return
            }
        } catch let f as SteuerFehler where f.status == 403 {
            server.merkeRechte(ohne: "pflegen")
            scanMeldung[id] = String(localized: "Einlesen braucht das Recht pflegen.")
            return
        } catch {
            scanMeldung[id] = Fehlertext.anzeige(error)
            return
        }
        verfolgen(id, server)
    }

    private func verfolgen(_ id: String, _ server: ServerVerbindung) {
        scanVerfolgen[id]?.cancel()
        scanVerfolgen[id] = Task { [weak self] in
            // hoechstens eine Stunde
            for _ in 0..<1800 {
                guard let self, let a = self.scan[id], Self.scanOffen(a) else { break }
                try? await Task.sleep(for: Self.scanTakt)
                guard !Task.isCancelled, let c = server.client else { return }
                do {
                    self.scan[id] = try await c.json(Auftrag.self, "GET", "/auftraege/\(ServerVerbindung.pfadteil(a.id))")
                } catch {
                    self.scanMeldung[id] = Fehlertext.anzeige(error)
                    return
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.scanVerfolgen[id] = nil
            if let a = self.scan[id] { Startargumente.log("SCAN \(id): \(a.id) \(a.status.rawValue) \(a.meldungCode ?? "")") }
            // Danach Quellen (Dateizahl, eingelesen) und eine offene Dateiliste neu
            await self.ladeQuellen(server)
            if let i = self.inhalt[id], i.geladen { await self.ladeInhalt(id, filter: i.filter, server) }
        }
    }

    /// Laufenden Scan abbrechen (`DELETE /auftraege/{id}`, Recht pflegen): die schon gerechneten Pruefsummen bleiben
    func scanAbbrechen(_ id: String, _ server: ServerVerbindung) async {
        guard let a = scan[id], Self.scanOffen(a), let c = server.client else { return }
        abbrechen[id] = true
        defer { abbrechen[id] = nil }
        do {
            // 200 mit dem Auftrag (status abgebrochen)
            scan[id] = try await c.json(Auftrag.self, "DELETE", "/auftraege/\(ServerVerbindung.pfadteil(a.id))")
            Startargumente.log("SCAN \(id): \(a.id) abgebrochen, jetzt \(scan[id]?.status.rawValue ?? "?")")
        } catch {
            scanMeldung[id] = Fehlertext.anzeige(error)
        }
    }

    /// Pruefsummen-Teil des Scans: rechnet gerade (`scan_pruefsummen`) bzw. wartet auf das Nachtfenster
    static func rechnetPruefsummen(_ a: Auftrag) -> Bool { scanOffen(a) && a.meldungCode == "scan_pruefsummen" }
    static func wartetAufNacht(_ a: Auftrag) -> Bool { scanOffen(a) && a.meldungCode == "scan_pruefsummen_wartet" }

    /// "SHA-256 1a2b3c4d…" fuer die Dateiliste (die ersten acht Zeichen; ganz in quellen_lesen)
    static func summeText(_ sha: String?) -> String? {
        guard let sha, sha.count >= 8 else { return nil }
        return "SHA-256 \(sha.prefix(8))…"
    }

    static func scanText(_ a: Auftrag) -> String {
        let m = AuftragText.meldung(a)
        if a.status == .fertig { return m ?? String(localized: "Eingelesen") }
        return [AuftragText.status(a.status), m].compactMap { $0 }.joined(separator: ": ")
    }

    /// Taegliche Sicherung setzen ("HH:MM") bzw. ausschalten (nil); Recht `verwalten`
    @discardableResult
    func setzeSicherung(_ uhrzeit: String?, server: ServerVerbindung, umwandler: UmwandlerLager) async throws -> Einstellungen {
        do {
            let e = try await umwandler.setze(EinstellungenAenderung(sicherungTaeglich: uhrzeit.map { .setzen($0) } ?? .loeschen), server: server)
            sicherungMeldung = nil
            return e
        } catch {
            sicherungMeldung = Fehlertext.anzeige(error)
            throw error
        }
    }

    // MARK: Texte

    /// "03:30 · Ordner 2026-11-10_0330" aus "2026-11-10T03:30:02+01:00 2026-11-10_0330"
    static func letzteSicherung(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        let teile = s.split(separator: " ", maxSplits: 1).map(String.init)
        let zeit = ServerVerbindung.zeitpunkt(teile[0]).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? teile[0]
        return teile.count > 1 ? String(localized: "\(zeit) · Ordner \(teile[1])") : zeit
    }

    /// "11.11.2026, 03:30" aus `naechste_sicherung` (ISO 8601)
    static func naechsteSicherung(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return ServerVerbindung.zeitpunkt(s).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? s
    }

    /// "Wiederhergestellt aus der Sicherung vom 10.11.2026, 03:30" aus `sicherung_wiederhergestellt` (Server ab 7b67be9,
    /// nur lesend): nach `installieren.sh --wiederherstellen` sieht der Nutzer, aus welchem Stand seine Mediathek kommt.
    /// Nur anzeigen, nichts ausloesen.
    static func wiederhergestellt(_ w: SicherungWiederhergestellt?) -> String? {
        guard let w, !w.stand.isEmpty else { return nil }
        let stand = ServerVerbindung.zeitpunkt(w.stand).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? w.stand
        return String(localized: "Wiederhergestellt aus der Sicherung vom \(stand)")
    }

    /// Zweite Zeile: wann eingespielt und von welcher Fassung der Stand stammt
    static func wiederhergestelltDetail(_ w: SicherungWiederhergestellt) -> String {
        let am = ServerVerbindung.zeitpunkt(w.am).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? w.am
        return w.version.isEmpty ? String(localized: "eingespielt \(am)") : String(localized: "eingespielt \(am) · Server \(w.version)")
    }

    /// Halbe Stunden fuer die Wahl der Uhrzeit (alle Plattformen, auch tvOS ohne Zeitwahl)
    static let uhrzeiten: [String] = (0..<48).map { String(format: "%02d:%02d", $0 / 2, $0 % 2 * 30) }

    static func lastText(_ l: Last?) -> String? {
        guard let l else { return nil }
        var t: [String] = []
        if let la = l.loadavg, la.count == 3 {
            t.append(String(localized: "Load \(la.map { $0.formatted(.number.precision(.fractionLength(2))) }.joined(separator: " / "))"))
        }
        if let k = l.kerne { t.append(String(localized: "\(k) Kerne")) }
        if let io = l.iowaitProzent { t.append(String(localized: "iowait \(io.formatted(.number.precision(.fractionLength(0)))) %")) }
        if let ms = l.katalogMs { t.append(String(localized: "Katalog \(ms) ms")) }
        if l.streamLaeuft == true { t.append(String(localized: "Stream läuft")) }
        return t.joined(separator: " · ")
    }

    static func quelleText(_ q: Quelle) -> String {
        var t = [q.erreichbar ? String(localized: "erreichbar") : String(localized: "nicht erreichbar")]
        if let d = q.dateien { t.append(String(localized: "\(d) Dateien")) }
        if let z = q.zuletztGescannt.flatMap(ServerVerbindung.zeitpunkt) {
            t.append(String(localized: "eingelesen \(z.formatted(date: .abbreviated, time: .shortened))"))
        }
        return t.joined(separator: " · ")
    }

    // MARK: Links der Quelle (`Quelle.links`, wie die Web-Verwaltung: Ziel, Art, verfolgt oder Grund)

    /// Links einer Quelle aus `GET /quellen` (sonst aus `GET /quellen/{id}`); leer bei Servern ohne `links`
    func links(_ id: String) -> [Quellenlink] {
        quellen.first { $0.id == id }?.links ?? einzeln[id]?.links ?? []
    }

    func linksUmschalten(_ id: String) {
        if linksOffen.contains(id) { linksOffen.remove(id) } else { linksOffen.insert(id) }
    }

    /// "25 Links, alle verfolgt" bzw. "25 Links, 2 nicht verfolgt" (dann als Warnung)
    static func linksText(_ l: [Quellenlink]) -> (text: String, warnung: Bool) {
        let offen = l.filter { !$0.verfolgt }.count
        let n = String(localized: "\(l.count) Links")
        if offen == 0 { return (n + ", " + String(localized: "alle verfolgt"), false) }
        return (n + ", " + String(localized: "\(offen) nicht verfolgt"), true)
    }

    static func linkArtText(_ a: QuellenlinkArt) -> String {
        switch a {
        case .ordner: String(localized: "Ordner")
        case .datei: String(localized: "Datei")
        default: a.rawValue
        }
    }

    /// Warum der Server dem Link nicht folgt (offene Aufzaehlung: unbekannte mit ihrem Code)
    static func linkGrundText(_ g: QuellenlinkGrund) -> String {
        switch g {
        case .ausserhalb: String(localized: "Ziel außerhalb der Quellen")
        case .gesperrt: String(localized: "Ziel gesperrt (Datenordner des Servers oder Systemordner)")
        case .fremderEigentuemer: String(localized: "Link gehört einem fremden Benutzer")
        case .schleife: String(localized: "Ziel ist der Ordner selbst oder einer darüber")
        case .zielFehlt: String(localized: "Ziel fehlt")
        default: g.rawValue
        }
    }

    /// Eine Zeile je Link: Pfad (mit Ziel, das der Server nur mit Recht pflegen nennt), Art · verfolgt oder warum nicht
    static func linkText(_ l: Quellenlink) -> (pfad: String, text: String, warnung: Bool) {
        let stand = l.verfolgt ? String(localized: "verfolgt")
            : [String(localized: "nicht verfolgt"), l.grund.map(linkGrundText)].compactMap { $0 }.joined(separator: ": ")
        return (l.ziel.map { "\(l.pfad) → \($0)" } ?? l.pfad, linkArtText(l.art) + " · " + stand, !l.verfolgt)
    }

    static func aufraeumenText(_ a: Aufraeumen) -> String {
        let n = a.verschoben.count, b = a.bleibt.count, t = a.titelEntfernt.count
        if a.probe {
            return String(localized: "Vorschau: \(n) Sidecars nach \(a.ziel), \(t) Titel aus dem Katalog, \(b) bleiben")
        }
        return String(localized: "Aufgeräumt: \(n) Sidecars nach \(a.ziel), \(t) Titel aus dem Katalog, \(b) bleiben")
    }

    /// Fuer Einstellungen > Ueber: "filmhort-server 0.2.0 · Protokoll 1.0.0-rc.1"
    static func ueberText(_ a: ServerAuskunft?) -> String? {
        guard let a else { return nil }
        let sw = [a.software?.name, a.software?.version].compactMap { $0 }.joined(separator: " ")
        return [sw.isEmpty ? nil : sw, String(localized: "Protokoll \(a.protokollVersion)")].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Steuerung

    func json(_ server: ServerVerbindung, umwandler: UmwandlerLager) -> JSONWert {
        let a = auskunft
        let (ampel, grund) = LastAmpel.bewerte(a?.last)
        var o: [String: JSONWert] = [
            "stand": .text(stand.rawValue),
            "name": a.map { .text($0.name) } ?? .null,
            "version": a?.software?.version.map(JSONWert.text) ?? .null,
            "software": a?.software?.name.map(JSONWert.text) ?? .null,
            "protokoll": a.map { .text($0.protokollVersion) } ?? .null,
            "ampel": .text(ampel.rawValue),
            "ampel_grund": grund.map(JSONWert.text) ?? .null,
            "last": .text(Self.lastText(a?.last) ?? ""),
            "app_version": .text(Produkt.version),
        ]
        if let l = a?.last {
            var x: [String: JSONWert] = [:]
            if let la = l.loadavg { x["loadavg"] = .liste(la.map { .zahl($0) }) }
            if let k = l.kerne { x["kerne"] = .ganz(k) }
            if let io = l.iowaitProzent { x["iowait_prozent"] = .zahl(io) }
            if let ms = l.katalogMs { x["katalog_ms"] = .ganz(ms) }
            if let s = l.streamLaeuft { x["stream_laeuft"] = .bool(s) }
            o["last_werte"] = .objekt(x)
        }
        o["sicherung"] = sicherungJSON(server, umwandler: umwandler)
        o["aktualisierung"] = aktualisierungJSON(server)
        // Was die Seite anbietet (Checkliste 1.0.0 Abschnitt 4): je Operation, Herkunft, aus 404 gelernt
        o["faehigkeiten"] = faehigkeiten.json()
        if let e = a?.einrichtung { o["einrichtung"] = .text(e.rawValue) }
        if let g = gesundheit {
            o["status"] = .text(g.status)
            o["gruende"] = .liste(gruende.map { ["code": .text($0.rawValue), "text": .text(ServerHinweis.text($0, umwandler: umwandler.uebersicht?.umwandler))] })
        }
        if let m = meldung { o["meldung"] = .text(m) }
        return .objekt(o)
    }

    func sicherungJSON(_ server: ServerVerbindung, umwandler: UmwandlerLager) -> JSONWert {
        let e = umwandler.einstellungen
        let stand: String = server.darfVerwalten == false ? "kein_zugriff" : umwandler.einstellungenStand.rawValue
        var s: [String: JSONWert] = ["stand": .text(stand), "darf_aendern": .bool(server.darfVerwalten == true)]
        s["taeglich"] = e?.sicherungTaeglich.map(JSONWert.text) ?? .null
        s["letzte"] = e?.sicherungLetzte.map(JSONWert.text) ?? .null
        s["naechste"] = e?.naechsteSicherung.map(JSONWert.text) ?? .null
        s["herkunft"] = e?.herkunft["sicherung_taeglich"].map(JSONWert.text) ?? .null
        // Server ab 7b67be9: aus welchem Stand zuletzt wiederhergestellt (fehlt, wenn nie)
        if let w = e?.sicherungWiederhergestellt {
            s["wiederhergestellt"] = .objekt(["stand": .text(w.stand), "am": .text(w.am), "version": .text(w.version),
                                              "text": Self.wiederhergestellt(w).map(JSONWert.text) ?? .null])
        }
        if let m = sicherungMeldung ?? umwandler.einstellungenFehler { s["meldung"] = .text(m) }
        return .objekt(s)
    }

    func quellenJSON(_ server: ServerVerbindung) -> JSONWert {
        var o: [String: JSONWert] = ["stand": .text(quellenStand.rawValue), "darf_aufraeumen": .bool(server.darfPflegen != false),
                                     "darf_einlesen": .bool(server.darfPflegen != false), "darf_dateien": .bool(server.darfVerwalten != false)]
        o["eintraege"] = .liste(quellen.map { q in
            var x: [String: JSONWert] = ["id": .text(q.id), "name": .text(q.name), "art": .text(q.art.rawValue),
                                         "erreichbar": .bool(q.erreichbar), "text": .text(Self.quelleText(q))]
            x["dateien"] = q.dateien.map(JSONWert.ganz) ?? .null
            x["zuletzt_gescannt"] = q.zuletztGescannt.map(JSONWert.text) ?? .null
            x["wurzel"] = q.wurzel.map(JSONWert.text) ?? .null
            // Dateien, die der Server nicht lesen darf (Server-Sitzung 65): nur, wenn es welche gibt
            if let n = Self.nichtLesbar(self, q) {
                x["nicht_lesbar"] = .ganz(n)
                x["nicht_lesbar_text"] = .text(Self.nichtLesbarText(n))
            }
            // Links der Quelle (Server ab 1d90169): immer alle, auch wenn die Liste auf dem Bildschirm zu ist
            let ls = links(q.id)
            if !ls.isEmpty {
                x["links_text"] = .text(Self.linksText(ls).text)
                x["links_nicht_verfolgt"] = .ganz(ls.filter { !$0.verfolgt }.count)
                x["links_offen"] = .bool(linksOffen.contains(q.id))
                x["links"] = .liste(ls.map { k in
                    let z = Self.linkText(k)
                    var y: [String: JSONWert] = ["pfad": .text(k.pfad), "art": .text(k.art.rawValue), "verfolgt": .bool(k.verfolgt),
                                                 "text": .text(z.text)]
                    y["ziel"] = k.ziel.map(JSONWert.text) ?? .null
                    y["grund"] = (k.grund?.rawValue).map(JSONWert.text) ?? .null
                    return .objekt(y)
                })
            }
            if let v = verwaist(q.id) {
                x["verwaiste_sidecars"] = .ganz(v.count)
                x["verwaist"] = .liste(v.prefix(50).map { s in
                    ["pfad": .text(s.pfad), "titel": .liste(s.titel.map { t in
                        ["id": .text(t.id), "titel": .text(t.titel), "im_katalog": .bool(t.imKatalog),
                         "haengt": .liste((t.haengt ?? []).map(JSONWert.text))]
                    })]
                })
            }
            if let a = aufraeumen[q.id] {
                x["aufraeumen"] = ["probe": .bool(a.probe), "ziel": .text(a.ziel), "verschoben": .liste(a.verschoben.map(JSONWert.text)),
                                   "titel_entfernt": .liste(a.titelEntfernt.map(JSONWert.text)),
                                   "bleibt": .liste(a.bleibt.map { ["pfad": .text($0.pfad), "grund": .text($0.grund)] }),
                                   "text": .text(Self.aufraeumenText(a))]
            }
            if let m = aufraeumenMeldung[q.id] { x["meldung"] = .text(m) }
            if let a = scan[q.id] {
                var y: [String: JSONWert] = ["auftrag_id": .text(a.id), "status": .text(a.status.rawValue), "text": .text(Self.scanText(a))]
                y["meldung_code"] = a.meldungCode.map(JSONWert.text) ?? .null
                y["fortschritt"] = a.fortschritt.map(JSONWert.zahl) ?? .null
                y["pruefsummen"] = .bool(a.parameter?["pruefsummen"]?.bool ?? false)
                y["rechnet_pruefsummen"] = .bool(Self.rechnetPruefsummen(a))
                y["wartet_auf_nachtfenster"] = .bool(Self.wartetAufNacht(a))
                if let w = a.meldungWerte { y["werte"] = .objekt(w) }
                x["scan"] = .objekt(y)
            }
            x["mit_pruefsummen"] = .bool(mitPruefsummen[q.id] == true)
            if let m = scanMeldung[q.id] { x["scan_meldung"] = .text(m) }
            if let i = inhalt[q.id] {
                var y: [String: JSONWert] = ["filter": .text(i.filter.rawValue), "filter_text": .text(i.filter.text), "laedt": .bool(i.laedt),
                                             "mehr": .bool(i.weiter != nil)]
                y["eintraege"] = .liste(i.eintraege.map { e in
                    var z: [String: JSONWert] = ["pfad": .text(e.pfad), "groesse": .ganz(Int(e.groesse)), "medienart": .text(e.medienart.rawValue),
                                                 "text": .text(Self.inhaltText(e).text), "warnung": .bool(Self.inhaltText(e).warnung)]
                    z["datei_ids"] = .liste((e.dateiIds ?? []).map(JSONWert.text))
                    z["sidecar"] = e.sidecar.map(JSONWert.text) ?? .null
                    z["verfuegbar_grund"] = e.verfuegbarGrund.map(JSONWert.text) ?? .null
                    z["sha256"] = e.sha256.map(JSONWert.text) ?? .null
                    return .objekt(z)
                })
                if let m = i.meldung { y["meldung"] = .text(m) }
                x["dateien_liste"] = .objekt(y)
            }
            if befunde[q.id] != nil { x["befunde"] = befundeJSON(q.id) }
            return .objekt(x)
        })
        if let m = quellenMeldung { o["meldung"] = .text(m) }
        return .objekt(o)
    }
}

/// Hinweise zu den Gruenden aus `GET /gesundheit` (offene Aufzaehlung: unbekannte mit ihrem Code)
enum ServerHinweis {
    static func text(_ g: GesundheitGrund, umwandler: [Umwandlerstand]? = nil) -> String {
        switch g {
        case .platzKnapp:
            String(localized: "Im Datenordner des Servers ist kaum noch Platz. Er liest nichts ein und nimmt keine Ergebnisse an, bis wieder Platz frei ist.")
        case .sicherungPlatzKnapp:
            String(localized: "Im Ordner der Sicherungen ist kaum noch Platz. Die tägliche Sicherung fällt aus, bis wieder Platz frei ist.")
        case .neustartNachAbsturz:
            String(localized: "Der Server wurde in der letzten Stunde nach einem Absturz oder Stromausfall neu gestartet.")
        case .umwandlerOhneWerkzeug:
            UmwandlerText.ohneWerkzeugHinweis(umwandler)
                ?? String(localized: "Dem Umwandler fehlt ffmpeg. Abspielen geht; Ton, DVDs und Vorschaubilder werden erst umgewandelt, wenn ffmpeg auf dem Server installiert ist.")
        default:
            String(localized: "Der Server meldet eine Einschränkung: \(g.rawValue)")
        }
    }
}

/// Einstellungen ▸ Server-Stand
struct ServerSeiteAnsicht: View {
    @Environment(ServerVerbindung.self) private var server
    @Environment(Oberflaeche.self) private var oberflaeche
    @FocusState private var fokus: String?
    @State private var bestaetigen: String?

    var body: some View {
        let l = oberflaeche.serverSeite
        let u = oberflaeche.umwandler
        // Fokuswunsch der Steuerung (`fokus`): erst zur Zeile rollen, dann setzt `fokusAbgleich` den Fokus. tvOS verwirft
        // einen Fokus auf eine noch nicht erzeugte Zeile (Befund 21: quelle_links:qu-archiv blieb unerreicht, der Fokus
        // stand auf "Täglich sichern"). scrollTo braucht `.id`, die Kennung allein reicht nicht.
        ScrollViewReader { rollen in
        Form {
            Section {
                if let a = l.auskunft {
                    LabeledContent("Server", value: a.name)
                    LabeledContent("Version", value: [a.software?.name, a.software?.version].compactMap { $0 }.joined(separator: " ").nilWennLeer ?? "–")
                        .kennung("server_version")
                    LabeledContent("Protokoll", value: a.protokollVersion)
                        .kennung("server_protokoll")
                    let (ampel, grund) = LastAmpel.bewerte(a.last)
                    LabeledContent {
                        HStack(spacing: 6) {
                            Image(systemName: "circle.fill").foregroundStyle(ampel.farbe).accessibilityHidden(true)
                            Text(ampel.text)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Last")
                            if let t = ServerSeiteLager.lastText(a.last), !t.isEmpty {
                                Text(grund.map { "\(t) — \($0)" } ?? t).font(.caption).foregroundStyle(.nebentext)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .kennung("server_last")
                } else if l.stand == .unbekannt {
                    ProgressView()
                }
                LabeledContent("App", value: Produkt.version).kennung("app_version")
                ForEach(l.gruende, id: \.self) { g in
                    Label(ServerHinweis.text(g, umwandler: u.uebersicht?.umwandler), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.warnung)
                        .kennung("server_hinweis:\(g.rawValue)")
                }
                if let m = l.meldung { Text(m).foregroundStyle(Color.warnung).kennung("server_meldung") }
            } header: {
                Text("Stand")
            }

            ServerAktualisierungAbschnitt(fokus: $fokus)

            Section {
                sicherung(l, u)
            } header: {
                Text("Sicherung")
            } footer: {
                Text("Der Server sichert sein Datenverzeichnis täglich zur gewählten Uhrzeit (Ortszeit des Servers) und behält sieben Stände.")
            }

            // Nur, wenn der Server die Einstellung nennt (Server-Sitzung 59); sonst kein Abschnitt
            if let t = u.tmdb {
                TMDBEinstellungTeil(stand: t, darf: server.darfVerwalten == true, speichert: u.speichert, meldung: u.tmdbFehler,
                                    fokus: $fokus, setzen: { await u.setzeTMDB($0, server: server) })
            }

            Section {
                if l.quellenStand == .unbekannt { ProgressView() }
                if l.quellenStand == .nicht_unterstuetzt {
                    Text("Der Server nennt keine Quellen.").foregroundStyle(.nebentext)
                }
                if let m = l.quellenMeldung { Text(m).foregroundStyle(Color.warnung) }
                ForEach(l.quellen, id: \.id) { q in quelle(l, q) }
            } header: {
                Text("Quellen")
            } footer: {
                Text("Aufräumen verschiebt die Sidecars fehlender Dateien in den Ordner .verwaist der Quelle; gelöscht wird nichts. Titel mit Fortschritt oder auf der Merkliste bleiben.")
            }

            if l.quellenStand == .da, server.darfVerwalten != false, l.faehigkeiten.kann(.quellenLaufzeit) {
                Section {
                    quelleHinzufuegen(l)
                } header: {
                    Text("Quelle hinzufügen")
                } footer: {
                    Text("Ein Ordner auf dem Server, etwa eine Platte unter /media. Der Server liest ihn gleich ein. Wurzel, Systemordner und sein eigenes Datenverzeichnis lehnt er ab.")
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Server-Stand")
        #if os(tvOS)
        .onChange(of: oberflaeche.fokusZiel) { _, z in if let z { rollen.scrollTo(z, anchor: .center) } }
        #endif
        }
        .fokusAbgleich($fokus)
        .task { await l.lade(server, umwandler: u) }
        .confirmationDialog("Sidecars verschieben?", isPresented: Binding(get: { bestaetigen != nil }, set: { if !$0 { bestaetigen = nil } }),
                            titleVisibility: .visible) {
            Button("Aufräumen", role: .destructive) {
                guard let id = bestaetigen else { return }
                bestaetigen = nil
                Task { _ = try? await l.ausfuehren(id, server) }
            }
            .kennung("aufraeumen_bestaetigen")
            Button("Abbrechen", role: .cancel) { bestaetigen = nil }
        } message: {
            if let id = bestaetigen, let a = l.aufraeumen[id] { Text(ServerSeiteLager.aufraeumenText(a)) }
        }
    }

    @ViewBuilder private func sicherung(_ l: ServerSeiteLager, _ u: UmwandlerLager) -> some View {
        let darf = server.darfVerwalten == true
        if server.darfVerwalten == false || u.einstellungenStand == .kein_zugriff {
            Text("Die Sicherung sieht und ändert nur ein Zugang mit dem Recht verwalten.").foregroundStyle(.nebentext)
                .kennung("sicherung_kein_zugriff")
        } else if let e = u.einstellungen {
            let an = e.sicherungTaeglich != nil
            Toggle("Täglich sichern", isOn: Binding(get: { an }, set: { neu in
                Task { try? await l.setzeSicherung(neu ? (e.sicherungTaeglich ?? "03:30") : nil, server: server, umwandler: u) }
            }))
            .disabled(!darf || u.speichert)
            .steuerbar("sicherung_taeglich", fokus: $fokus).id("sicherung_taeglich")
            if let z = e.sicherungTaeglich {
                Picker("Uhrzeit", selection: Binding(get: { z }, set: { neu in
                    Task { try? await l.setzeSicherung(neu, server: server, umwandler: u) }
                })) {
                    ForEach(ServerSeiteLager.uhrzeiten.contains(z) ? ServerSeiteLager.uhrzeiten : [z] + ServerSeiteLager.uhrzeiten, id: \.self) {
                        Text($0).tag($0)
                    }
                }
                .disabled(!darf || u.speichert)
                .steuerbar("sicherung_uhrzeit", fokus: $fokus).id("sicherung_uhrzeit")
            }
            LabeledContent("Letzte Sicherung", value: ServerSeiteLager.letzteSicherung(e.sicherungLetzte) ?? String(localized: "seit dem Start keine"))
                .kennung("sicherung_letzte")
            // Server ab 0.2.0 (e84cdbf): Beginn der naechsten Sicherung, nur lesend; fehlt, wenn aus
            if let n = ServerSeiteLager.naechsteSicherung(e.naechsteSicherung) {
                LabeledContent("Nächste Sicherung", value: n)
                    .kennung("sicherung_naechste")
            }
            // Nach dem Wiederherstellen (installieren.sh --wiederherstellen): aus welchem Stand, nur Anzeige
            if let w = e.sicherungWiederhergestellt, let t = ServerSeiteLager.wiederhergestellt(w) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t)
                    Text(ServerSeiteLager.wiederhergestelltDetail(w)).font(.footnote).foregroundStyle(.nebentext)
                }
                .accessibilityElement(children: .combine)
                .kennung("sicherung_wiederhergestellt")
            }
            if let m = l.sicherungMeldung { Text(m).foregroundStyle(Color.fehler).kennung("sicherung_meldung") }
        } else if u.einstellungenStand == .nicht_unterstuetzt {
            Text("Der Server kennt keine Einstellungen.").foregroundStyle(.nebentext)
        } else if let m = u.einstellungenFehler {
            Text(m).foregroundStyle(Color.warnung)
        } else {
            ProgressView()
        }
    }

    @ViewBuilder private func quelle(_ l: ServerSeiteLager, _ q: Quelle) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: q.erreichbar ? "externaldrive.fill.badge.checkmark" : "externaldrive.badge.xmark")
                    .foregroundStyle(q.erreichbar ? Color.erfolg : Color.fehler).accessibilityHidden(true)
                Text(q.name).font(.headline)
            }
            // Umbrechen statt kuerzen (Audit: "Text clipped" bei langer Zeile mit Datum)
            Text(ServerSeiteLager.quelleText(q)).font(.caption).foregroundStyle(.nebentext)
                .fixedSize(horizontal: false, vertical: true)
            if let v = l.verwaist(q.id), !v.isEmpty {
                Text("\(v.count) verwaiste Sidecars").font(.caption).foregroundStyle(Color.warnung)
                    .fixedSize(horizontal: false, vertical: true)
                    .kennung("verwaist:\(q.id)")
            }
            if let n = ServerSeiteLager.nichtLesbar(l, q) {
                Text(ServerSeiteLager.nichtLesbarText(n)).font(.caption).foregroundStyle(Color.warnung)
                    .fixedSize(horizontal: false, vertical: true)
                    .kennung("nicht_lesbar:\(q.id)")
            }
            let ls = l.links(q.id)
            if !ls.isEmpty {
                let z = ServerSeiteLager.linksText(ls)
                Text(z.text).font(.caption).foregroundStyle(z.warnung ? Color.warnung : Color.nebentext)
                    .fixedSize(horizontal: false, vertical: true)
                    .kennung("links:\(q.id)")
            }
            if let a = l.aufraeumen[q.id] {
                Text(ServerSeiteLager.aufraeumenText(a)).font(.caption).fixedSize(horizontal: false, vertical: true)
                    .kennung("aufraeumen_text:\(q.id)")
            }
            if let m = l.aufraeumenMeldung[q.id] { Text(m).font(.caption).foregroundStyle(Color.fehler) }
        }
        .accessibilityElement(children: .combine)
        .kennung("quelle:\(q.id)")
        if let v = l.verwaist(q.id), !v.isEmpty, server.darfPflegen != false {
            Button("Aufräumen: Vorschau") { Task { _ = try? await l.vorschau(q.id, server) } }
                .disabled(l.arbeitet != nil)
                .steuerbar("aufraeumen_vorschau:\(q.id)", fokus: $fokus).id("aufraeumen_vorschau:\(q.id)")
            if let a = l.aufraeumen[q.id], a.probe, !a.verschoben.isEmpty {
                Button("Aufräumen …", role: .destructive) { bestaetigen = q.id }
                    .disabled(l.arbeitet != nil)
                    .steuerbar("aufraeumen:\(q.id)", fokus: $fokus).id("aufraeumen:\(q.id)")
            }
        }
        links(l, q)
        // Einlesen (Recht pflegen): wie "Jetzt einlesen" der Web-Verwaltung, der Auftrag wird bis zum Ende verfolgt
        if server.darfPflegen != false {
            let a = l.scan[q.id]
            let offen = a.map(ServerSeiteLager.scanOffen) ?? false
            // Wie die Web-Verwaltung: danach SHA-256 je Datei (liest jede ganz; ausserhalb des Nachtfensters wartet er)
            Toggle("Mit Prüfsummen", isOn: Binding(get: { l.mitPruefsummen[q.id] == true },
                                                    set: { l.mitPruefsummen[q.id] = $0 }))
                .disabled(offen)
                .steuerbar("quelle_pruefsummen:\(q.id)", fokus: $fokus).id("quelle_pruefsummen:\(q.id)")
            if l.mitPruefsummen[q.id] == true, !offen {
                Text("Liest jede Video- und Abbilddatei ganz (am Raspberry Pi etwa 20 Minuten je 100 GB). Außerhalb des Nachtfensters für Umwandlungen wartet der Server damit; abbrechen lässt es sich jederzeit, schon gerechnete Summen bleiben.")
                    .font(.caption).foregroundStyle(.nebentext).fixedSize(horizontal: false, vertical: true)
                    .kennung("pruefsummen_hinweis:\(q.id)")
            }
            Button(offen ? "Wird eingelesen …" : "Jetzt einlesen") { Task { await l.scannen(q.id, server) } }
                .disabled(offen || !q.erreichbar)
                .steuerbar("quelle_scannen:\(q.id)", fokus: $fokus).id("quelle_scannen:\(q.id)")
            if let a {
                // Fortschritt nach Bytes, solange die Pruefsummen rechnen (der Text nennt GB)
                if ServerSeiteLager.rechnetPruefsummen(a), let f = a.fortschritt {
                    ProgressView(value: min(max(f, 0), 1)).kennung("scan_fortschritt:\(q.id)")
                }
                Text(ServerSeiteLager.scanText(a)).font(.caption)
                    .foregroundStyle(a.status == .fehler ? Color.fehler : offen ? Color.nebentext : Color.erfolg)
                    .fixedSize(horizontal: false, vertical: true)
                    .kennung("scan_stand:\(q.id)")
                if ServerSeiteLager.wartetAufNacht(a) {
                    Text("Die Prüfsummen rechnet der Server im Nachtfenster weiter; die App muss dafür nicht offen sein.")
                        .font(.caption).foregroundStyle(.nebentext).fixedSize(horizontal: false, vertical: true)
                        .kennung("scan_nachtfenster:\(q.id)")
                }
                if offen {
                    Button("Einlesen abbrechen", role: .destructive) { Task { await l.scanAbbrechen(q.id, server) } }
                        .disabled(l.abbrechen[q.id] == true)
                        .steuerbar("quelle_scan_abbrechen:\(q.id)", fokus: $fokus).id("quelle_scan_abbrechen:\(q.id)")
                }
            }
            if let m = l.scanMeldung[q.id] {
                Text(m).font(.caption).foregroundStyle(Color.fehler).kennung("scan_meldung:\(q.id)")
            }
        }
        // Dateien der Quelle (Recht verwalten)
        if server.darfVerwalten != false {
            let i = l.inhalt[q.id]
            Button(i == nil ? "Dateien anzeigen" : "Dateien ausblenden") {
                if i == nil { Task { await l.ladeInhalt(q.id, server) } } else { l.inhaltSchliessen(q.id) }
            }
            .steuerbar("quelle_inhalt:\(q.id)", fokus: $fokus).id("quelle_inhalt:\(q.id)")
            if let i {
                Button("Filter: \(i.filter.text)") { Task { await l.ladeInhalt(q.id, filter: i.filter.naechster, server) } }
                    .disabled(i.laedt)
                    .steuerbar("quelle_filter:\(q.id)", fokus: $fokus).id("quelle_filter:\(q.id)")
                if let m = i.meldung { Text(m).font(.caption).foregroundStyle(Color.fehler).kennung("inhalt_meldung:\(q.id)") }
                if i.geladen, i.eintraege.isEmpty {
                    Text("Keine Dateien").font(.caption).foregroundStyle(.nebentext).kennung("inhalt_leer:\(q.id)")
                }
                ForEach(Array(i.eintraege.enumerated()), id: \.offset) { n, e in
                    let z = ServerSeiteLager.inhaltText(e)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.pfad).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Text(z.text).font(.caption).foregroundStyle(z.warnung ? Color.warnung : Color.nebentext)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .kennung("datei:\(q.id):\(n + 1)")
                    #if os(tvOS)
                    // Auf dem Fernseher ohne Fokus nicht erreichbar: die Zeilen sind fokussierbar (nur lesen)
                    .focusable()
                    #endif
                }
                if i.laedt { ProgressView() }
                if i.weiter != nil {
                    Button("Mehr") { Task { await l.ladeInhalt(q.id, mehr: true, server) } }
                        .disabled(i.laedt)
                        .steuerbar("quelle_mehr:\(q.id)", fokus: $fokus).id("quelle_mehr:\(q.id)")
                }
            }
            if l.faehigkeiten.kann(.befunde) { befunde(l, q) }
        }
    }

    /// Links der Quelle (`Quelle.links`): nur lesen, zum Aufklappen (am Pi 25 in einer Quelle). Die Zahl und ob einer
    /// nicht verfolgt wird, steht schon im Kopf der Quelle.
    @ViewBuilder private func links(_ l: ServerSeiteLager, _ q: Quelle) -> some View {
        let ls = l.links(q.id)
        if !ls.isEmpty {
            let offen = l.linksOffen.contains(q.id)
            Button(offen ? "Links ausblenden" : "Links anzeigen") { l.linksUmschalten(q.id) }
                .steuerbar("quelle_links:\(q.id)", fokus: $fokus).id("quelle_links:\(q.id)")
            if offen {
                ForEach(Array(ls.enumerated()), id: \.offset) { n, k in
                    let z = ServerSeiteLager.linkText(k)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(z.pfad).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Text(z.text).font(.caption).foregroundStyle(z.warnung ? Color.warnung : Color.nebentext)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .kennung("link:\(q.id):\(n + 1)")
                    #if os(tvOS)
                    // Wie die Dateizeilen: auf dem Fernseher nur mit Fokus erreichbar (nur lesen)
                    .focusable()
                    #endif
                }
            }
        }
    }

    /// Befunde der Quelle (Recht verwalten): nur lesen. Gibt es Sidecars zum Aufraeumen, steht oben schon
    /// "Aufraeumen: Vorschau"; ein Befund loest selbst nichts aus. Der Knopf steht immer da (die Zahl der verwaisten
    /// Sidecars kennt die App nur fuer die ersten 20 Quellen), ohne Befunde heisst es "Keine Befunde".
    @ViewBuilder private func befunde(_ l: ServerSeiteLager, _ q: Quelle) -> some View {
        let b = l.befunde[q.id]
        Button(b == nil ? "Befunde anzeigen" : "Befunde ausblenden") {
            if b == nil { Task { await l.ladeBefunde(q.id, server) } } else { l.befundeSchliessen(q.id) }
        }
        .disabled(b?.laedt == true)
        .steuerbar("quelle_befunde:\(q.id)", fokus: $fokus).id("quelle_befunde:\(q.id)")
        if let b {
            if b.laedt { ProgressView() }
            if let m = b.meldung {
                Text(m).font(.caption).foregroundStyle(Color.fehler).kennung("befunde_meldung:\(q.id)")
            }
            if let d = b.daten {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ServerSeiteLager.befundeText(d)).font(.caption).fixedSize(horizontal: false, vertical: true)
                    let vs = ServerSeiteLager.vorschlaegeText(d)
                    if !vs.isEmpty {
                        Text("Vorschläge: \(vs)").font(.caption).foregroundStyle(.nebentext).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .kennung("befunde_zaehler:\(q.id)")
                ForEach(Array(d.befunde.enumerated()), id: \.offset) { n, e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.pfad).font(.callout).fixedSize(horizontal: false, vertical: true)
                        Text(ServerSeiteLager.befundText(e)).font(.caption).foregroundStyle(.nebentext)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(ServerSeiteLager.vorschlagText(e)).font(.caption)
                            .foregroundStyle(e.vorschlag == "behalten" ? Color.warnung : Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .kennung("befund:\(q.id):\(n + 1)")
                    #if os(tvOS)
                    .focusable()
                    #endif
                }
                if d.befunde.contains(where: { $0.vorschlag == "sidecar_verwaisen" }), server.darfPflegen != false {
                    Text("Sidecars ohne Titel räumt „Aufräumen“ oben auf (erst Vorschau, dann Rückfrage).")
                        .font(.caption).foregroundStyle(.nebentext).fixedSize(horizontal: false, vertical: true)
                        .kennung("befunde_hinweis:\(q.id)")
                }
            }
        }
    }

    /// Ordner am Server als Quelle aufnehmen (Recht verwalten, nur auf dem Bildschirm)
    @ViewBuilder private func quelleHinzufuegen(_ l: ServerSeiteLager) -> some View {
        @Bindable var l = l
        TextField("/media/filme", text: $l.neuerOrdner)
            #if os(iOS)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()
            .kennung("quelle_neu_ordner")
        Button(l.anlegenLaeuft ? "Wird angelegt …" : "Als Quelle aufnehmen") { Task { await l.quelleAnlegen(server) } }
            .disabled(l.anlegenLaeuft || l.neuerOrdner.trimmingCharacters(in: .whitespaces).isEmpty)
            .steuerbar("quelle_anlegen", fokus: $fokus).id("quelle_anlegen")
        if let m = l.anlegenMeldung {
            Text(m).font(.caption).foregroundStyle(l.anlegenFehler ? Color.fehler : Color.erfolg)
                .fixedSize(horizontal: false, vertical: true)
                .kennung("quelle_anlegen_meldung")
        }
    }
}

import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Testing
@testable import FilmhortSteuerung

@MainActor
func katalog(fuer app: AppAttrappe) -> SteuerKatalog {
    let z = Zugangsliste(ablage: SpeicherAblage())
    return SteuerKatalog.app(app, zugaenge: z, kopplung: Kopplung(zugaenge: z), auskunft: {
        DienstAuskunft(version: "0.1", mcp: [], api: [], fingerabdruck: nil, lan: false, bonjour: nil)
    }, steuerEinstellungen: { [] })
}

/// Wartet (Hauptthread frei), bis `bedingung` gilt; false nach `sekunden`.
@MainActor
func warte(_ sekunden: Double = 5, bis bedingung: () -> Bool) async -> Bool {
    let ende = ContinuousClock.now + .milliseconds(Int(sekunden * 1000))
    while ContinuousClock.now < ende {
        if bedingung() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return bedingung()
}

@MainActor
@Suite("Server-Weg", .serialized)
struct ServerWegTests {
    /// Attrappe mit gekoppeltem Server (fuer titel_id) und laufendem Server-Weg.
    func aufbau() async throws -> (MockMediathek, AppAttrappe, GeraeteWeg) {
        let m = try MockMediathek()
        try await m.starte()
        let app = AppAttrappe()
        _ = try await app.serverVerbinden(adresse: m.adresse, fingerabdruck: m.fingerabdruck)
        _ = try await app.serverKoppeln(code: MockMediathek.code)
        let k = katalog(fuer: app)
        let weg = GeraeteWeg(app: app) { k }
        weg.mindestabstand = .milliseconds(300)
        weg.takt = .milliseconds(50)
        weg.wartezeiten = [0, 1]
        return (m, app, weg)
    }

    func konto(_ m: MockMediathek, fingerabdruck: String? = nil) -> GeraeteWeg.Konto {
        GeraeteWeg.Konto(adresse: m.adresse, fingerabdruck: fingerabdruck ?? m.fingerabdruck, token: MockMediathek.geraeteToken,
                         geraetID: MockMediathek.geraetID)
    }

    @Test("Kopplung mit dem Server: Anfrage mit Faehigkeiten, Code, geraet_id und Token; falscher Fingerabdruck scheitert")
    func kopplung() async throws {
        let m = try MockMediathek()
        try await m.starte()
        defer { m.stoppe() }
        let app = AppAttrappe()
        let g = app.geraet()
        let c = MediathekClient(adresse: m.adresse, fingerabdruck: m.fingerabdruck)
        let (v, gesehen) = try await c.kopplungAnfragen(PairingAnfrage(geraetName: g.name, geraetArt: g.art, plattform: g.plattform,
                                                                         faehigkeiten: g.faehigkeiten))
        #expect(v.status == .wartet)
        #expect(gesehen == m.fingerabdruck)
        #expect(m.kopplungAnfrage?.faehigkeiten == g.faehigkeiten)
        await #expect(throws: SteuerFehler.self) { _ = try await c.kopplungBestaetigen(v.id, code: "000000") }
        let r = try await c.kopplungBestaetigen(v.id, code: MockMediathek.code)
        #expect(r.geraetId == MockMediathek.geraetID)
        #expect(r.token == MockMediathek.geraeteToken)

        let falsch = MediathekClient(adresse: m.adresse, fingerabdruck: String(repeating: "ab", count: 32))
        do {
            _ = try await falsch.sende("POST", "/pairing", koerper: Data("{}".utf8))
            Issue.record("falscher Fingerabdruck wurde angenommen")
        } catch let f as SteuerFehler {
            #expect(f.code == "fingerabdruck")
        }
    }

    @Test("Verbinden: Faehigkeiten per PATCH, Zustand sofort, Befehl ueber den Server fuehrt den Katalog aus")
    func befehle() async throws {
        let (m, app, weg) = try await aufbau()
        defer { m.stoppe(); weg.beenden() }
        weg.starte(konto(m))
        #expect(await warte { weg.status == .verbunden && m.verbunden }, "\(weg.status) \(weg.letzterFehler ?? "-") sse=\(m.sseAnfragen) faeh=\(m.faehigkeiten != nil)")
        #expect(m.faehigkeiten == app.geraet().faehigkeiten)
        #expect(await warte { !m.zustaende.isEmpty })
        #expect(m.zustaende.first?.status == .leer)

        let fern = Fernbedienung(server: m)
        // Start mit Titel, Tonsprache englisch (Spur 3) und Untertitel deutsch (SRT, Spur 6, Code "ger")
        #expect(await fern.sende(["titel_id": "tit-0001", "audio_sprache": "en", "untertitel_sprache": "de", "position": 600],
                                 pfad: "wiedergabe") == 202)
        #expect(await warte { app.adresse == "titel:tit-0001" && app.untertitel == 6 })
        #expect(app.audio == 3)
        #expect(app.position == 600)
        #expect(await warte { m.zustaende.last?.status == .spielt && m.zustaende.last?.untertitelSpur == 6 })

        #expect(await fern.sende(["befehl": "pause"]) == 202)
        #expect(await warte { m.zustaende.last?.status == .pausiert })
        #expect(app.status == .pausiert)
        #expect(await fern.sende(["befehl": "kapitel", "kapitel": 3]) == 202)
        #expect(await warte { m.zustaende.last?.position == 1200 })
        #expect(weg.letzterFehler == nil)

        // Fachlicher Fehler: Tonspur gibt es nicht; die App meldet ihn, die Verbindung bleibt
        #expect(await fern.sende(["befehl": "audio_spur", "spur": 99]) == 202)
        #expect(await warte { weg.letzterFehler?.contains("Tonspur") == true })
        #expect(weg.status == .verbunden)
    }

    @Test("Neustart mit Ansage: server.-Ereignisse kommen aus demselben Strom (Filter mit server.), Befehle weiter")
    func serverEreignisse() async throws {
        let (m, app, weg) = try await aufbau()
        defer { weg.beenden(); m.stoppe() }
        var gesehen: [SSEEreignis] = []
        weg.serverEreignis = { gesehen.append($0) }
        weg.starte(konto(m))
        #expect(await warte { weg.status == .verbunden })
        // Der Filter nimmt server. dazu (sonst kaeme die Ansage bei gefiltertem Strom nicht an)
        let adresse = m.sseAdresse?.removingPercentEncoding ?? ""
        #expect(adresse.contains("geraet.befehl") && adresse.contains("server.") && adresse.contains("zuordnung.geaendert"), "\(adresse)")
        m.serverEreignis("server.neustart_angekuendigt",
                         ["sekunden": 30, "um": "2026-11-11T20:15:30Z", "grund": "aktualisierung", "version": "0.3.1"])
        #expect(await warte { gesehen.count == 1 })
        #expect(gesehen.first?.typ == "server.neustart_angekuendigt")
        let w = try JSONWert.lies(Data((gesehen.first?.daten ?? "{}").utf8))
        #expect(w["daten"]?["sekunden"]?.ganz == 30)
        #expect(w["daten"]?["version"]?.text == "0.3.1")
        m.serverEreignis("server.neustart_abgesagt", ["grund": "einspielen_fehlgeschlagen"])
        #expect(await warte { gesehen.count == 2 })
        #expect(gesehen.last?.typ == "server.neustart_abgesagt")
        // Ein Server-Ereignis ist kein Befehl; Befehle laufen danach wie bisher
        #expect(weg.letzterBefehl == nil)
        #expect(await Fernbedienung(server: m).sende(["befehl": "pause"]) == 202)
        #expect(await warte { app.zustand().status == .pausiert || weg.letzterBefehl != nil })
    }

    @Test("Zustand hoechstens einmal je mindestabstand, Statuswechsel sofort")
    func drosselung() async throws {
        let (m, app, weg) = try await aufbau()
        defer { m.stoppe(); weg.beenden() }
        _ = try await app.starte(Wiedergabeauftrag(quelle: .adresse("http://x/film.mkv")))
        weg.mindestabstand = .seconds(1)
        weg.starte(konto(m))
        #expect(await warte { weg.status == .verbunden && !m.zustaende.isEmpty })
        try await Task.sleep(for: .milliseconds(1100))
        let vorher = m.zustaende.count
        // 2 s lang alle 50 ms eine neue Position: hoechstens 2 bis 3 Meldungen. Unter Last dauern die 40 Schlafpausen
        // laenger (GitHub-Runner: Test 7,7 s statt 3,4 s, 6 Meldungen); die Drossel erlaubt je angefangene Sekunde eine,
        // also gilt die gemessene Dauer
        let beginn = ContinuousClock.now
        for i in 0..<40 {
            app.position = Double(i)
            try await Task.sleep(for: .milliseconds(50))
        }
        let dauer = ContinuousClock.now - beginn
        let positionsMeldungen = m.zustaende.count - vorher
        let hoechstens = max(3, Int((dauer / .seconds(1)).rounded(.up)) + 1)
        #expect(positionsMeldungen >= 1 && positionsMeldungen <= hoechstens,
                "\(positionsMeldungen) Meldungen in \(dauer) (hoechstens \(hoechstens))")
        // Statuswechsel kurz nach einer Meldung: kommt trotzdem sofort
        let n = m.zustaende.count
        app.status = .pausiert
        #expect(await warte(0.5) { m.zustaende.count > n && m.zustaende.last?.status == .pausiert })
    }

    @Test("Anhalten (Hintergrund): letzter Zustand, Verbindung zu, Server antwortet 409; Neustart mit Last-Event-ID")
    func anhalten() async throws {
        let (m, app, weg) = try await aufbau()
        defer { m.stoppe(); weg.beenden() }
        weg.starte(konto(m))
        #expect(await warte { weg.status == .verbunden && m.verbunden })
        let fern = Fernbedienung(server: m)
        _ = try await app.starte(Wiedergabeauftrag(quelle: .adresse("http://x/film.mkv")))
        #expect(await fern.sende(["befehl": "pause"]) == 202)
        #expect(await warte { app.status == .pausiert })

        let n = m.zustaende.count
        await weg.anhalten("Hintergrund")
        #expect(weg.status == .angehalten("Hintergrund"))
        #expect(m.zustaende.count > n)
        #expect(await warte { !m.verbunden })
        #expect(await fern.sende(["befehl": "weiter"]) == 409)

        weg.starte(konto(m))
        #expect(await warte { weg.status == .verbunden && m.verbunden })
        #expect(m.letzteEventIDKopf != nil)
        #expect(await fern.sende(["befehl": "weiter"]) == 202)
        #expect(await warte { app.status == .spielt })
    }

    @Test("Server trennt: neuer Versuch; Token widerrufen: abgelehnt, kein weiterer Versuch")
    func wiederverbinden() async throws {
        let (m, _, weg) = try await aufbau()
        defer { m.stoppe(); weg.beenden() }
        weg.starte(konto(m))
        #expect(await warte { weg.status == .verbunden })
        m.trenneStrom()
        #expect(await warte { m.sseAnfragen >= 2 && weg.status == .verbunden })

        m.gesperrt = true
        m.trenneStrom()
        #expect(await warte {
            if case .abgelehnt = weg.status { return true }
            return false
        })
        let anfragen = m.sseAnfragen
        try await Task.sleep(for: .milliseconds(1500))
        #expect(m.sseAnfragen == anfragen)
        #expect(!weg.laeuft)
    }

    @Test("Server ohne /geraete-Routen (wie der Pi): SSE bleibt offen, Fehler sichtbar, nicht abgelehnt")
    func ohneGeraeteRouten() async throws {
        let (m, _, weg) = try await aufbau()
        defer { m.stoppe(); weg.beenden() }
        m.ohneGeraeteRouten = true
        weg.starte(konto(m))
        #expect(await warte { weg.status == .verbunden && m.verbunden })
        #expect(m.faehigkeiten == nil)
        #expect(m.zustaende.isEmpty)
        #expect(await warte { weg.letzterFehler?.contains("Unbekannter Pfad") == true })
        try await Task.sleep(for: .milliseconds(400))
        #expect(weg.status == .verbunden)
    }

    @Test("Falscher Fingerabdruck: keine Verbindung")
    func nagel() async throws {
        let (m, _, weg) = try await aufbau()
        defer { m.stoppe(); weg.beenden() }
        weg.starte(konto(m, fingerabdruck: String(repeating: "0", count: 64)))
        #expect(await warte {
            if case .wartet = weg.status { return true }
            return false
        })
        #expect(!m.verbunden)
        #expect(m.zustaende.isEmpty)
    }
}

@Suite("SSE und Sprache")
struct SSEUndSpracheTests {
    @Test("SSE-Zeilen nach WHATWG: Kommentar, mehrzeilige Daten, id, event, Leerzeile schliesst ab")
    func sse() {
        var l = SSELeser()
        var e: [SSEEreignis] = []
        for z in [": lebt", "", "id: 7", "event: geraet.befehl", "data: {\"a\":", "data: 1}", "", "data:x", ""] {
            if let x = l.zeile(z) { e.append(x) }
        }
        #expect(e == [SSEEreignis(id: "7", typ: "geraet.befehl", daten: "{\"a\":\n1}"), SSEEreignis(id: nil, typ: "message", daten: "x")])
    }

    @Test("Sprachcodes: de, deu, ger, de-AT gleich; und nie")
    func sprache() {
        #expect(Sprache.gleich("ger", "de"))
        #expect(Sprache.gleich("deu", "de-AT"))
        #expect(Sprache.gleich("fre", "fra"))
        #expect(Sprache.gleich("eng", "en_US"))
        #expect(!Sprache.gleich("eng", "de"))
        #expect(!Sprache.gleich("und", "und"))
    }
}

@MainActor
@Suite("Ton, Untertitel, Glaettung")
struct SpurWerkzeugTests {
    func rufe(_ app: AppAttrappe, _ name: String, _ a: JSONWert) async throws -> WerkzeugErgebnis {
        let w = try #require(katalog(fuer: app).werkzeug(name))
        let z = try Zugangsliste(ablage: SpeicherAblage()).neu(name: "t", rolle: .steuern, gueltigFuer: nil, herkunft: "start", token: "t").0
        return try await Aufrufer.$aktuell.withValue(Aufrufer(zugang: z, adresse: nil, weg: "test")) { try await w.fuehreAus(a) }
    }

    func fehlercode(_ app: AppAttrappe, _ name: String, _ a: JSONWert) async -> String? {
        do {
            _ = try await rufe(app, name, a)
            return nil
        } catch let f as WerkzeugFehler {
            return f.daten?["code"]?.text ?? f.meldung
        } catch {
            return "\(error)"
        }
    }

    @Test("aktualisierung_kanal: nichts fest eingebaut, Fingerabdruck je Geraet setzbar und zuruecksetzbar, Server ohne Kanal")
    func kanalVorgabe() async throws {
        let app = AppAttrappe()
        var o = try await rufe(app, "aktualisierung_kanal_lesen", [:]).struktur?.objekt ?? [:]
        #expect(o["vorgabe"] == .null && o["fingerabdruck_fest"] == .null)
        #expect(o["fingerabdruck_quelle"]?.text == "fehlt" && o["fingerabdruck"] == .null)
        #expect(await fehlercode(app, "aktualisierung_kanal_setzen", ["fingerabdruck": "zu-kurz"]) == "ungueltige_anfrage")
        #expect(await fehlercode(app, "aktualisierung_kanal_setzen", ["server_bestaetigen": true]) == "keine_aktualisierung")
        let f = Data(repeating: 7, count: 32).base64EncodedString()
        o = try await rufe(app, "aktualisierung_kanal_setzen", ["fingerabdruck": .text(f)]).struktur?.objekt ?? [:]
        #expect(o["fingerabdruck"]?.text == f && o["fingerabdruck_quelle"]?.text == "gesetzt")
        o = try await rufe(app, "aktualisierung_kanal_setzen", ["zuruecksetzen": true]).struktur?.objekt ?? [:]
        #expect(o["fingerabdruck_quelle"]?.text == "fehlt" && o["fingerabdruck"] == .null)
    }

    @Test("bildraender_setzen: speichern haelt den Overscan-Ausgleich, Ausschalten verwirft Ungespeichertes, zuruecksetzen loescht")
    func bildraenderAusgleich() async throws {
        let app = AppAttrappe()
        func o(_ e: WerkzeugErgebnis) -> [String: JSONWert] { e.struktur?.objekt ?? [:] }
        var b = o(try await rufe(app, "bildraender_lesen", [:]))
        #expect(b["ausgleich_gespeichert"]?.bool == false && b["ungespeichert"]?.bool == false)
        // Einschalten und Werte in einer Anfrage: die Werte gelten (einschalten zuerst)
        b = o(try await rufe(app, "bildraender_setzen", ["aktiv": true, "groesse": 96, "versatz_x": 8]))
        #expect(b["groesse"]?.zahl == 96 && b["ungespeichert"]?.bool == true && b["wirksam"]?.objekt?["groesse"]?.zahl == 96)
        b = o(try await rufe(app, "bildraender_setzen", ["speichern": true]))
        #expect(b["ausgleich_gespeichert"]?.bool == true && b["ungespeichert"]?.bool == false)
        #expect(b["gespeichert"]?.objekt?["groesse"]?.zahl == 96 && b["gespeichert"]?.objekt?["versatz_x"]?.zahl == 8)
        // Geaendert, nicht gespeichert, ausgeschaltet: zurueck auf den gespeicherten Ausgleich, der weiter gilt
        _ = try await rufe(app, "bildraender_setzen", ["groesse": 120])
        let t = try await rufe(app, "bildraender_setzen", ["aktiv": false])
        b = o(t)
        #expect(b["aktiv"]?.bool == false && b["groesse"]?.zahl == 96 && b["wirksam"]?.objekt?["groesse"]?.zahl == 96)
        #expect(t.text.contains("Ausgleich gespeichert"))
        // Speichern und Ausschalten in einer Anfrage: gespeichert vor dem Ausschalten
        b = o(try await rufe(app, "bildraender_setzen", ["aktiv": false, "groesse": 97, "speichern": true]))
        #expect(b["gespeichert"]?.objekt?["groesse"]?.zahl == 97)
        // Zuruecksetzen: Standard, nichts gespeichert
        b = o(try await rufe(app, "bildraender_setzen", ["zuruecksetzen": true]))
        #expect(b["ausgleich_gespeichert"]?.bool == false && b["groesse"]?.zahl == 100
                && b["gespeichert"]?.objekt?["standard"]?.bool == true && b["veraendert"]?.bool == false)
    }

    @Test("tonspur_waehlen: nach Sprache (DTS franzoesisch), nach Nummer; TrueHD ohne Kern nicht abspielbar")
    func tonspur() async throws {
        let app = AppAttrappe()
        _ = try await app.starte(Wiedergabeauftrag(quelle: .adresse("http://x/film.mkv")))
        let e = try await rufe(app, "tonspur_waehlen", ["sprache": "fr"])
        #expect(e.struktur?["spur"]?["codec"]?.text == "DTS")
        #expect(app.audio == 4)
        _ = try await rufe(app, "tonspur_waehlen", ["spur": 3])
        #expect(app.audio == 3)
        #expect(await fehlercode(app, "tonspur_waehlen", ["sprache": "ja"]) == "nicht_unterstuetzt")
        #expect(await fehlercode(app, "tonspur_waehlen", ["spur": 5]) == "nicht_unterstuetzt")
        #expect(await fehlercode(app, "tonspur_waehlen", ["sprache": "it"]) == "nicht_gefunden")
        #expect(await fehlercode(app, "tonspur_waehlen", ["spur": 6]) == "ungueltige_anfrage")
    }

    @Test("untertitel_waehlen: SRT nach Sprache, PGS nicht abspielbar, aus")
    func untertitel() async throws {
        let app = AppAttrappe()
        _ = try await app.starte(Wiedergabeauftrag(quelle: .adresse("http://x/film.mkv")))
        let e = try await rufe(app, "untertitel_waehlen", ["sprache": "deu"])
        #expect(e.struktur?["spur"]?["nummer"]?.ganz == 6)
        #expect(app.untertitel == 6)
        #expect(await fehlercode(app, "untertitel_waehlen", ["spur": 7]) == "nicht_unterstuetzt")
        let aus = try await rufe(app, "untertitel_waehlen", ["aus": true])
        #expect(aus.struktur?["spur"] == .null)
        #expect(app.untertitel == nil)
    }

    @Test("untertitel_waehlen: Untertiteldateien (Spur ab 10001) mit Quelle, SDH, Datei; Sprache ohne erzwungene")
    func untertitelDateien() async throws {
        let app = AppAttrappe()
        _ = try await app.starte(Wiedergabeauftrag(quelle: .adresse("http://x/film.mkv")))
        let liste = try await rufe(app, "spuren_auflisten", [:])
        let datei = try #require(liste.struktur?["spuren"]?.liste?.first { $0["nummer"]?.ganz == 10001 })
        #expect(datei["quelle"]?.text == "datei" && datei["sdh"]?.bool == true && datei["datei"]?.text == "Beispiel (2024).en.sdh.srt")
        // Englisch: PGS 7 nicht abspielbar, also die Datei
        let e = try await rufe(app, "untertitel_waehlen", ["sprache": "en"])
        #expect(e.struktur?["spur"]?["nummer"]?.ganz == 10001)
        #expect(e.struktur?["spur"]?["quelle"]?.text == "datei")
        #expect(app.untertitel == 10001)
        // Deutsch: die eingebettete vor der erzwungenen Datei; die erzwungene nach Nummer
        #expect(try await rufe(app, "untertitel_waehlen", ["sprache": "de"]).struktur?["spur"]?["nummer"]?.ganz == 6)
        let f = try await rufe(app, "untertitel_waehlen", ["spur": 10002])
        #expect(f.struktur?["spur"]?["erzwungen"]?.bool == true)
        #expect(app.untertitel == 10002)
    }

    @Test("glaettung: lesen, setzen, nicht verfuegbarer Modus")
    func glaettung() async throws {
        let app = AppAttrappe()
        let g = try await rufe(app, "glaettung_lesen", [:])
        #expect(g.struktur?["verfuegbar"]?.liste?.count == 2)
        // Standard ist die Automatik, mit Probe
        #expect(g.struktur?["modus"]?.text == "automatisch")
        #expect(g.struktur?["probe"]?.liste?.first?["klasse"]?.text == "1080p")
        let s = try await rufe(app, "glaettung_setzen", ["modus": "niedrigeLatenz"])
        #expect(s.struktur?["modus"]?.text == "niedrigeLatenz")
        #expect(await fehlercode(app, "glaettung_setzen", ["modus": "hoheQualitaet"]) == "nicht_unterstuetzt")
        #expect(await fehlercode(app, "glaettung_setzen", ["modus": "turbo"]) != nil)
        let z = try await rufe(app, "glaettung_setzen", ["modus": "automatisch"])
        #expect(z.struktur?["modus"]?.text == "automatisch" && z.struktur?["automatisch"]?.bool == true)
    }

    @Test("glaettung_umschalten: ohne Wiedergabe nichts_offen, sonst A/B hin und zurueck mit Einblendung")
    func glaettungUmschalten() async throws {
        let app = AppAttrappe()
        #expect(await fehlercode(app, "glaettung_umschalten", [:]) == "nichts_offen")
        app.adresse = "http://127.0.0.1:1/film.mkv"
        let aus = try await rufe(app, "glaettung_umschalten", [:])
        #expect(aus.struktur?["aus"]?.bool == true)
        #expect(aus.struktur?["einblendung"]?.text?.contains("AUS") == true)
        #expect(aus.struktur?["prozessor_ms"] != nil && aus.struktur?["umschaltungen"]?.ganz == 1)
        let an = try await rufe(app, "glaettung_umschalten", [:])
        #expect(an.struktur?["aus"]?.bool == false && an.struktur?["umschaltungen"]?.ganz == 2)
    }

    @Test("Policy: neue Werkzeuge brauchen steuern bzw. lesen")
    func rollen() {
        let k = katalog(fuer: AppAttrappe())
        for n in ["tonspur_waehlen", "untertitel_waehlen", "glaettung_setzen", "glaettung_umschalten"] {
            #expect(k.werkzeug(n)?.stufe == .interaktion)
            #expect(k.werkzeug(n)?.rolle == .steuern)
        }
        #expect(k.werkzeug("glaettung_lesen")?.rolle == .lesen)
    }
}

@MainActor
@Suite("Ansicht: Mediathek fuehren")
struct AnsichtMediathekTests {
    let t = SpurWerkzeugTests()

    func ansicht(_ app: AppAttrappe, _ a: JSONWert) async throws -> JSONWert {
        try #require(try await t.rufe(app, "ansicht_navigieren", a).struktur)
    }

    @Test("Mediathek: Liste mit IDs, Suche, Auswahl, Fokus, Titel oeffnen, zurueck, abspielen")
    func mediathek() async throws {
        let app = AppAttrappe()
        #expect(await t.fehlercode(app, "ansicht_navigieren", ["bildschirm": "mediathek"]) == "kein_server")
        _ = try await app.serverVerbinden(adresse: "https://server:48443", fingerabdruck: nil)
        _ = try await app.serverKoppeln(code: "123456")

        var v = try await ansicht(app, ["bildschirm": "mediathek"])
        #expect(v["bildschirm"]?.text == "mediathek")
        #expect(v["pfad"] == ["auswahl", "mediathek"])
        let ids = v["elemente"]?.liste?.compactMap { $0["id"]?.text } ?? []
        #expect(ids.contains("titel:tit-1") && ids.contains("titel:tit-3") && ids.contains("suche"))

        v = try await ansicht(app, ["suche": "ali", "auswahl": "titel:tit-1"])
        #expect(v["suche"]?.text == "ali")
        #expect(v["elemente"]?.liste?.filter { $0["art"]?.text == "eintrag" }.count == 1)
        #expect(v["auswahl"]?.text == "titel:tit-1" && v["fokus"]?.text == "titel:tit-1")
        #expect(await t.fehlercode(app, "ansicht_navigieren", ["fokus": "titel:tit-2"]) == "ungueltige_anfrage")

        v = try await ansicht(app, ["aktivieren": "titel:tit-1"])
        #expect(v["bildschirm"]?.text == "titel" && v["titel"]?.text == "Alien Covenant")
        v = try await ansicht(app, ["bildschirm": "zurueck"])
        #expect(v["bildschirm"]?.text == "mediathek")

        v = try await ansicht(app, ["titel_id": "tit-2", "aktivieren": "abspielen:dat-tit-2"])
        #expect(v["bildschirm"]?.text == "wiedergabe")
        #expect(app.adresse == "titel:tit-2")
    }
}

@Suite("Abgebrochene Anfrage")
struct AbbruchTests {
    /// Suche beim Tippen: eine neue Eingabe bricht die alte Anfrage ab. Das ist kein Verbindungsfehler; der Server darf
    /// danach nicht als getrennt gelten (sonst zeigte die Mediathek "Server nicht erreichbar" und probte).
    @Test("Abbruch wirft CancellationError und meldet keinen Verbindungsfehler")
    func abbruch() async throws {
        let m = try MockMediathek()
        try await m.starte()
        let c = MediathekClient(adresse: m.adresse, fingerabdruck: m.fingerabdruck)
        let t = Task { try await c.sende("GET", "/titel") }
        t.cancel()
        do {
            _ = try await t.value
        } catch {
            #expect(error is CancellationError, "\(error)")
        }
        #expect(ServerErreichbarkeit.geteilt.istGetrennt(m.adresse) == false)
    }
}

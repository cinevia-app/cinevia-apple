import XCTest

/// DVDs ohne MPEG-2 gegen `werkzeuge/umwandeln-attrappe.py` (tit-2005 ist dort eine DVD mit MPEG-2):
/// - tvOS und iOS: Detailseite mit der Karte "Diese DVD muss fuer dieses Geraet einmal umgewandelt werden", Knopf
///   "Umwandeln lassen" mit der echten Eingabe (Siri Remote bzw. Tippen), Platz in der Warteschlange, Fortschritt, danach
///   spielt die Fassung umgewandelt (dat-9005) von selbst.
/// - macOS: keine Karte, das Original (dat-2005) spielt (VideoToolbox kann MPEG-2).
/// - Ohne `pflegen` (zweite Attrappe mit --ohne-pflegen): Hinweis an den Verwalter statt des Knopfs.
/// - Auftragsliste (Einstellungen > Auftraege): fremde und eigene Auftraege, Platz, eigenen abbrechen.
/// - Auftragsliste oben (nur ohne MPEG-2): "DVDs, die fuer dieses Geraet umgewandelt werden muessen" mit Anzahl
///   (`GET /titel?umwandlung=moeglich`), ein Eintrag oeffnet die Detailseite.
/// - Alle DVDs fuer dieses Geraet umwandeln (Engine 10, Schritt 2): Vorschau mit Zahlen und uebersprungenen, dann
///   bestaetigen; danach vier eigene wartende Auftraege und keine DVD mehr offen.
/// - Warteschlange und Einstellungen des Umwandlers (Schritt 3): Nachtfenster einschalten mit der Eingabe der Plattform,
///   Tagesgrenze ueber die Steuerung; ohne `verwalten` nur lesend.
/// - Umwandler ohne ffmpeg (Server-Sitzung 33; `POST /attrappe/ohne-ffmpeg`): Hinweis in der Warteschlange und auf der
///   Server-Seite.
/// - Fehlgeschlagene Auftraege (Engine 11, Punkt 2; `POST /attrappe/fehler`): Meldung lesbar (ergebnis_unstimmig mit
///   Einzelheiten der Selbstpruefung, platz_knapp, dvd_unlesbar), "Wiederholen" mit der Eingabe der Plattform legt
///   einen neuen Auftrag an (`POST /auftraege/{id}/wiederholen`), der alte bleibt; ueber die Steuerung auftrag_wiederholen.
/// - Serienansicht (Hafenamt Lindholm, Staffel 1 sind in der Attrappe Folgen-DVDs): "Staffel fuer dieses Geraet
///   umwandeln" legt `POST /auftraege/stapel` an; danach ist der Knopf weg und die Liste der DVDs um drei kuerzer.
///
///     werkzeuge/demo-server.sh --hintergrund
///     werkzeuge/umwandeln-attrappe.py --schritt 3 &
///     werkzeuge/umwandeln-attrappe.py --port 8794 --ohne-pflegen &
///     werkzeuge/umwandeln-attrappe.py --port 8792 --ohne-verwalten &
///     werkzeuge/umwandeln-attrappe.py --port 8793 --umgewandelt --umgewandelt-datei Testdaten/dvd_umgewandelt_169.mkv &
///     TEST_RUNNER_FILMHORT_UMWANDELN=http://127.0.0.1:8795 TEST_RUNNER_FILMHORT_UMWANDELN_OHNE=http://127.0.0.1:8794 \
///       TEST_RUNNER_FILMHORT_UMWANDELN_ANAMORPH=http://127.0.0.1:8793 \
///       TEST_RUNNER_FILMHORT_UMWANDELN_OHNE_VERWALTEN=http://127.0.0.1:8792 \
///       xcodebuild test … -only-testing:Cinevia-tvOS-UITests/UmwandelnTests
@MainActor
final class UmwandelnTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47896
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func starte(_ server: String, halten: Bool = false) async throws -> XCUIApplication {
        try await post("\(server)/attrappe/zuruecksetzen?halten=\(halten ? 1 : 0)")
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token]
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func post(_ url: String) async throws {
        var r = URLRequest(url: URL(string: url)!, timeoutInterval: 10)
        r.httpMethod = "POST"
        _ = try await URLSession.shared.data(for: r)
    }

    /// Anfrage an die Steuerung der App; liefert das JSON
    @discardableResult
    func steuerung(_ methode: String, _ pfad: String, _ koerper: [String: String]? = nil, status soll: Int = 200) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 30)
        r.httpMethod = methode
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let koerper {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
        }
        var letzter = ""
        for _ in 0..<20 {
            do {
                let (d, a) = try await URLSession.shared.data(for: r)
                let status = (a as? HTTPURLResponse)?.statusCode ?? 0
                XCTAssertEqual(status, soll, "\(methode) \(pfad): \(String(decoding: d, as: UTF8.self).prefix(300))")
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                letzter = "\(error)"
                try await Task.sleep(for: .seconds(1))  // Steuerung startet noch
            }
        }
        XCTFail("Steuerung nicht erreichbar: \(letzter)")
        return [:]
    }

    /// Wartet, bis die App mit dem Server gekoppelt ist (die Kopplung aus -server laeuft beim Start nebenher)
    func warteAufServer() async throws {
        for _ in 0..<30 {
            let s = try await steuerung("GET", "/server")
            let l = (s["server"] as? [[String: Any]]) ?? []
            if l.contains(where: { $0["gekoppelt"] as? Bool == true }) || s["gekoppelt"] as? Bool == true { return }
            try await Task.sleep(for: .seconds(1))
        }
        XCTFail("App nicht gekoppelt")
    }

    /// Element suchen; auf dem iPhone liegt es oft unter dem Kopf der Seite (Listen erzeugen Zeilen erst beim Rollen)
    func finde(_ app: XCUIApplication, _ id: String, timeout: Double = 15) -> Bool {
        let e = element(app, id)
        if e.waitForExistence(timeout: timeout / 3) { return true }
        #if os(iOS)
        for _ in 0..<6 where !e.exists {
            app.swipeUp()
            if e.waitForExistence(timeout: 1.5) { return true }
        }
        #elseif os(tvOS)
        // Zeilen ausserhalb des Bildes stehen nicht im Baum: mit der Fernbedienung nach unten (die Warteschlange ist mit
        // "laeuft seit" und "naechste fertig" laenger geworden, der Abschnitt Umwandler rutscht unter den Rand)
        for _ in 0..<15 where !e.exists {
            XCUIRemote.shared.press(.down)
            if e.waitForExistence(timeout: 1) { return true }
        }
        #endif
        return e.waitForExistence(timeout: timeout / 3)
    }

    func oeffneDVD(_ app: XCUIApplication) async throws {
        try await warteAufServer()
        try await steuerung("POST", "/ansicht", ["titel_id": "tit-2005"])
        XCTAssertTrue(element(app, "umwandeln").waitForExistence(timeout: 5) || finde(app, "abspielen:dat-2005", timeout: 20),
                      "Detailseite der DVD")
    }

    /// Knopf mit der Eingabe der Plattform druecken: Siri Remote (Fokus ueber die Steuerung, liegt die Zeile ausserhalb
    /// des Bildes, mit der Taste nach unten hin), Tippen, Klicken
    func druecke(_ app: XCUIApplication, _ id: String) async throws {
        let e = element(app, id)
        XCTAssertTrue(finde(app, id), id)
        #if os(tvOS)
        var a = try await steuerung("POST", "/ansicht", ["fokus": id])
        for _ in 0..<25 where a["fokus"] as? String != id {
            XCUIRemote.shared.press(.down)
            try await Task.sleep(for: .milliseconds(400))
            a = try await steuerung("GET", "/ansicht")
        }
        XCTAssertEqual(a["fokus"] as? String, id, "Fokus")
        try await Task.sleep(for: .seconds(1))
        XCUIRemote.shared.press(.select)
        #elseif os(iOS)
        e.tap()
        #else
        e.click()
        #endif
    }

    func zustand() async throws -> [String: Any] { try await steuerung("GET", "/zustand") }

    func testKarteUmwandelnUndSpielen() async throws {
        guard let server = env["FILMHORT_UMWANDELN"] else { throw XCTSkip("FILMHORT_UMWANDELN fehlt (umwandeln-attrappe)") }
        let app = try await starte(server)
        try await oeffneDVD(app)
        #if os(macOS)
        // Der Mac kann MPEG-2: keine Karte, das Original spielt
        XCTAssertFalse(element(app, "umwandeln").exists, "keine Karte am Mac")
        try await steuerung("POST", "/wiedergabe", ["titel_id": "tit-2005"])
        let z = try await zustand()
        XCTAssertEqual(z["datei_id"] as? String, "dat-2005", "Original am Mac: \(z)")
        #else
        XCTAssertTrue(finde(app, "umwandeln"), "Karte")
        try await druecke(app, "umwandeln_anlegen")
        let stand = element(app, "umwandeln_stand")
        XCTAssertTrue(stand.waitForExistence(timeout: 10), "Stand des Auftrags")
        print("UMWANDELN Stand 1: \(stand.label)")
        XCTAssertTrue(stand.label.contains("2"), "Platz 2: \(stand.label)")
        XCTAssertTrue(element(app, "umwandeln_spielt_danach").exists, "Hinweis: spielt danach")
        XCTAssertFalse(element(app, "umwandeln_anlegen").exists, "kein zweiter Knopf")
        // Laeuft: Fortschritt mit Restzeit
        XCTAssertTrue(element(app, "umwandeln_fortschritt").waitForExistence(timeout: 30), "Fortschritt")
        print("UMWANDELN Stand 2: \(element(app, "umwandeln_stand").label)")
        let a = try await steuerung("GET", "/auftraege?titel_id=tit-2005")
        let u = a["umwandeln"] as? [String: Any]
        print("UMWANDELN auftraege_lesen: \(u ?? [:])")
        XCTAssertEqual(u?["spielt_danach"] as? Bool, true)
        // Fertig: die Fassung umgewandelt spielt von selbst
        var z: [String: Any] = [:]
        for _ in 0..<40 {
            z = try await zustand()
            if z["datei_id"] as? String == "dat-9005" { break }
            try await Task.sleep(for: .seconds(1))
        }
        print("UMWANDELN Zustand: \(z["status"] ?? "-") \(z["datei_id"] ?? "-")")
        XCTAssertEqual(z["datei_id"] as? String, "dat-9005", "Fassung umgewandelt spielt")
        #endif
    }

    /// Seitenverhaeltnis der Fassung umgewandelt (Befund dat-995 am iPad: 720x576 quadratisch statt 16:9). Dritte Attrappe
    /// mit `--umgewandelt --umgewandelt-datei Testdaten/dvd_umgewandelt_169.mkv` (SAR 64:45, DisplayUnit 3) auf Port 8793:
    /// die Diagnose nennt das Anzeige-Seitenverhaeltnis des gezeigten Bildes, auf allen drei Systemen.
    func testSeitenverhaeltnisUmgewandelt() async throws {
        guard let server = env["FILMHORT_UMWANDELN_ANAMORPH"] else {
            throw XCTSkip("FILMHORT_UMWANDELN_ANAMORPH fehlt (umwandeln-attrappe --umgewandelt-datei)")
        }
        _ = try await starte(server)
        try await warteAufServer()
        _ = try await steuerung("POST", "/wiedergabe", ["titel_id": "tit-2005", "datei_id": "dat-9005"])
        var d: [String: Any] = [:]
        for _ in 0..<30 {
            d = try await steuerung("GET", "/diagnose")
            if d["readyForDisplay"] as? Bool == true, d["displayedSize"] != nil { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        print("UMWANDELN Seitenverhaeltnis: \(d["displayedSize"] ?? "-") Anzeige \(d["displayedAspect"] ?? "-") Pixel \(d["pixelAspect"] ?? "-")")
        XCTAssertEqual(d["displayedSize"] as? String, "720x576")
        XCTAssertEqual(d["pixelAspect"] as? String, "64:45")
        XCTAssertEqual(d["displayedAspect"] as? String, "16:9")
        let z = try await zustand()
        XCTAssertEqual(z["datei_id"] as? String, "dat-9005")
    }

    /// Abspielversuch ueber die Steuerung (wie ein Weiterschauen-Klick): 409 umwandlung_noetig, Detailseite mit Karte
    func testAbspielversuchZeigtKarte() async throws {
        guard let server = env["FILMHORT_UMWANDELN"] else { throw XCTSkip("FILMHORT_UMWANDELN fehlt (umwandeln-attrappe)") }
        #if os(macOS)
        throw XCTSkip("Der Mac kann MPEG-2")
        #else
        let app = try await starte(server)
        try await warteAufServer()
        let f = try await steuerung("POST", "/wiedergabe", ["titel_id": "tit-2005"], status: 409)
        XCTAssertEqual(f["code"] as? String, "umwandlung_noetig", "\(f)")
        XCTAssertTrue(finde(app, "umwandeln"), "Karte nach dem Abspielversuch")
        XCTAssertTrue(finde(app, "umwandeln_anlegen"))
        #endif
    }

    func testOhnePflegenHinweis() async throws {
        guard let server = env["FILMHORT_UMWANDELN_OHNE"] else { throw XCTSkip("FILMHORT_UMWANDELN_OHNE fehlt (--ohne-pflegen)") }
        #if os(macOS)
        throw XCTSkip("Der Mac kann MPEG-2")
        #else
        let app = try await starte(server)
        try await oeffneDVD(app)
        XCTAssertTrue(finde(app, "umwandeln"), "Karte")
        XCTAssertTrue(finde(app, "umwandeln_hinweis"), "Hinweis an den Verwalter")
        XCTAssertFalse(element(app, "umwandeln_anlegen").exists, "kein Knopf ohne pflegen")
        #endif
    }

    /// Oeffnet Einstellungen > Auftraege (wie testAuftragslisteUndAbbrechen)
    func oeffneAuftraege(_ app: XCUIApplication) async throws {
        try await steuerung("POST", "/ansicht", ["bildschirm": "einstellungen"])
        #if os(tvOS)
        XCTAssertTrue(element(app, "auftraege").waitForExistence(timeout: 15))
        try await steuerung("POST", "/ansicht", ["aktivieren": "auftraege"])
        #else
        try await druecke(app, "auftraege")
        #endif
    }

    func testDVDsZumUmwandelnUndStaffel() async throws {
        guard let server = env["FILMHORT_UMWANDELN"] else { throw XCTSkip("FILMHORT_UMWANDELN fehlt (umwandeln-attrappe)") }
        let app = try await starte(server, halten: true)
        try await warteAufServer()
        let vorher = try await steuerung("GET", "/umzuwandeln")
        print("UMWANDELN umzuwandeln_lesen: \(vorher)")
        #if os(macOS)
        XCTAssertEqual(vorher["anzahl"] as? Int, 0, "Mac spielt MPEG-2: nichts umzuwandeln")
        try await oeffneAuftraege(app)
        XCTAssertTrue(finde(app, "auftrag:auf-2"), "Liste da")
        XCTAssertFalse(element(app, "umzuwandeln").exists, "kein Abschnitt auf dem Mac")
        #else
        XCTAssertEqual(vorher["anzahl"] as? Int, 4, "DVD-Titel und drei Folgen")
        try await oeffneAuftraege(app)
        let kopf = element(app, "umzuwandeln")
        XCTAssertTrue(finde(app, "umzuwandeln"), "Abschnitt DVDs")
        print("UMWANDELN Abschnitt: \(kopf.label)")
        XCTAssertTrue(kopf.label.contains("4"), "Anzahl im Kopf: \(kopf.label)")
        XCTAssertTrue(finde(app, "umzuwandeln:tit-2101"), "Folge-DVD in der Liste")
        // Eintrag oeffnet die Detailseite mit der Karte
        try await druecke(app, "umzuwandeln:tit-2005")
        XCTAssertTrue(finde(app, "umwandeln", timeout: 20), "Detailseite mit Karte")

        // Serienansicht: Staffel 1 umwandeln
        try await steuerung("POST", "/ansicht", ["bildschirm": "mediathek", "suche": "Hafenamt"])
        XCTAssertTrue(finde(app, "serie:ser-n-hafenamt-lindholm", timeout: 20), "Serie in der Mediathek")
        try await steuerung("POST", "/ansicht", ["aktivieren": "serie:ser-n-hafenamt-lindholm"])
        XCTAssertTrue(finde(app, "staffel_umwandeln:1", timeout: 20), "Knopf Staffel umwandeln")
        XCTAssertFalse(element(app, "staffel_umwandeln:2").exists, "Staffel 2 ohne DVDs")
        #if os(tvOS)
        try await steuerung("POST", "/ansicht", ["aktivieren": "staffel_umwandeln:1"])
        #else
        try await druecke(app, "staffel_umwandeln:1")
        let ja = element(app, "staffel_umwandeln_ja")
        XCTAssertTrue(ja.waitForExistence(timeout: 10), "Rueckfrage")
        ja.tap()
        #endif
        XCTAssertTrue(finde(app, "staffel_umwandeln_stand:1", timeout: 15), "Ergebnis unter der Staffel")
        print("UMWANDELN Stapel: \(element(app, "staffel_umwandeln_stand:1").label)")
        for _ in 0..<10 where element(app, "staffel_umwandeln:1").exists { try await Task.sleep(for: .seconds(1)) }
        XCTAssertFalse(element(app, "staffel_umwandeln:1").exists, "Knopf weg, Folgen warten")
        let l = try await steuerung("GET", "/auftraege")
        let eigene = ((l["eintraege"] as? [[String: Any]]) ?? []).filter { $0["eigen"] as? Bool == true && $0["status"] as? String == "wartet" }
        XCTAssertEqual(Set(eigene.compactMap { $0["titel_id"] as? String }), ["tit-2101", "tit-2102", "tit-2103"], "drei eigene Auftraege")
        let nachher = try await steuerung("GET", "/umzuwandeln")
        XCTAssertEqual(nachher["anzahl"] as? Int, 1, "nur noch die DVD tit-2005")
        #endif
    }

    /// Anfrage mit beliebigem JSON-Koerper (Zahlen, null)
    @discardableResult
    func steuerungJSON(_ methode: String, _ pfad: String, _ koerper: [String: Any], status soll: Int = 200) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 60)
        r.httpMethod = methode
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
        let (d, a) = try await URLSession.shared.data(for: r)
        XCTAssertEqual((a as? HTTPURLResponse)?.statusCode, soll, "\(methode) \(pfad): \(String(decoding: d, as: UTF8.self).prefix(300))")
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    /// Einstellungen des Demo-Servers (hinter der Attrappe) zuruecksetzen, damit die Tests einander nicht stoeren
    func einstellungenZuruecksetzen(_ server: String) async throws {
        var r = URLRequest(url: URL(string: "\(server)/api/v1/einstellungen")!, timeoutInterval: 10)
        r.httpMethod = "PATCH"
        r.setValue("Bearer demo", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(#"{"zuruecksetzen": true}"#.utf8)
        _ = try await URLSession.shared.data(for: r)
    }

    func testAlleDVDsEinreihen() async throws {
        guard let server = env["FILMHORT_UMWANDELN"] else { throw XCTSkip("FILMHORT_UMWANDELN fehlt (umwandeln-attrappe)") }
        try await einstellungenZuruecksetzen(server)
        let app = try await starte(server, halten: true)
        try await warteAufServer()
        try await oeffneAuftraege(app)
        #if os(macOS)
        XCTAssertTrue(finde(app, "auftrag:auf-2"), "Liste da")
        XCTAssertFalse(element(app, "dvds_einreihen").exists, "Mac spielt MPEG-2: kein Knopf")
        #else
        // Vorschau ueber die Steuerung: zaehlt nur
        let probe = try await steuerungJSON("POST", "/auftraege/einreihen", ["probe": true])
        print("UMWANDELN Vorschau (Steuerung): \(probe["zeilen"] ?? "-") \(probe["uebersprungen"] ?? "-")")
        XCTAssertEqual(probe["neu"] as? Int, 4)
        XCTAssertEqual(probe["filme"] as? Int, 1)
        XCTAssertEqual((probe["uebersprungen"] as? [[String: Any]])?.count, 2, "zwei Gruende")
        // Mit der Eingabe der Plattform: Knopf, Blatt mit Zahlen und Uebersprungenen, bestaetigen
        try await druecke(app, "dvds_einreihen")
        XCTAssertTrue(finde(app, "einreihen_zeile:1", timeout: 20), "Vorschau")
        let zeile = element(app, "einreihen_zeile:1").label
        print("UMWANDELN Vorschau: \(zeile) | \(element(app, "einreihen_zeile:2").label)")
        XCTAssertTrue(zeile.contains("4") && zeile.contains("1") && zeile.contains("3"), zeile)
        XCTAssertTrue(finde(app, "einreihen_uebersprungen:uebersprungen_abbild_fehlt"), "fehlendes Abbild genannt")
        XCTAssertTrue(element(app, "einreihen_uebersprungen:uebersprungen_abbild_fehlt").label.contains("4"), "mit Folgen")
        let vorher = try await steuerung("GET", "/auftraege")
        XCTAssertFalse(((vorher["eintraege"] as? [[String: Any]]) ?? []).contains { $0["eigen"] as? Bool == true }, "Vorschau legt nichts an")
        try await druecke(app, "einreihen_bestaetigen")
        XCTAssertTrue(finde(app, "einreihen_ergebnis", timeout: 20), "Ergebnis in der Liste")
        print("UMWANDELN Ergebnis: \(element(app, "einreihen_ergebnis").label)")
        XCTAssertFalse(element(app, "einreihen_bestaetigen").exists, "Blatt zu")
        let l = try await steuerung("GET", "/auftraege")
        let eigene = ((l["eintraege"] as? [[String: Any]]) ?? []).filter { $0["eigen"] as? Bool == true && $0["status"] as? String == "wartet" }
        XCTAssertEqual(Set(eigene.compactMap { $0["titel_id"] as? String }), ["tit-2005", "tit-2101", "tit-2102", "tit-2103"], "vier eigene")
        let nachher = try await steuerung("GET", "/umzuwandeln")
        XCTAssertEqual(nachher["anzahl"] as? Int, 0, "keine DVD mehr offen")
        #endif
    }

    func testUmwandlerEinstellungen() async throws {
        guard let server = env["FILMHORT_UMWANDELN"] else { throw XCTSkip("FILMHORT_UMWANDELN fehlt (umwandeln-attrappe)") }
        try await einstellungenZuruecksetzen(server)
        let app = try await starte(server, halten: true)
        try await warteAufServer()
        try await oeffneAuftraege(app)
        XCTAssertTrue(finde(app, "umwandler_uebersicht:1", timeout: 20), "Warteschlange")
        print("UMWANDELN Warteschlange: \(element(app, "umwandler_uebersicht:1").label) | \(element(app, "umwandler_uebersicht:2").label)")
        XCTAssertTrue(finde(app, "umwandler_nachtfenster"), "Schalter Nachtfenster")
        XCTAssertFalse(element(app, "umwandler_fenster_von").exists, "ohne Fenster keine Uhrzeiten")
        // Nachtfenster mit der Eingabe der Plattform einschalten
        #if os(macOS)
        element(app, "umwandler_nachtfenster").click()
        #elseif os(iOS)
        // Der Schalter sitzt rechts in der Zeile; ein Tippen auf die Mitte trifft nur die Beschriftung
        element(app, "umwandler_nachtfenster").coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        #else
        try await druecke(app, "umwandler_nachtfenster")
        #endif
        var e: [String: Any] = [:]
        for _ in 0..<10 {
            e = try await steuerung("GET", "/umwandler/einstellungen")
            if e["umwandlung_nachtfenster"] as? String != nil { break }
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertEqual(e["umwandlung_nachtfenster"] as? String, "23:00-06:30", "\(e)")
        XCTAssertTrue(finde(app, "umwandler_fenster_von", timeout: 10), "Beginn")
        // Tagesgrenze ueber die Steuerung, die Uebersicht nennt sie danach
        let n = try await steuerungJSON("PATCH", "/umwandler/einstellungen", ["umwandlung_je_tag": 3])
        XCTAssertEqual(n["umwandlung_je_tag"] as? Int, 3)
        let u = try await steuerung("GET", "/umwandler/uebersicht")
        XCTAssertEqual(u["je_tag"] as? Int, 3, "\(u)")
        XCTAssertEqual(u["nachtfenster"] as? String, "23:00-06:30")
        // Ausschalten mit null
        let aus = try await steuerungJSON("PATCH", "/umwandler/einstellungen", ["umwandlung_nachtfenster": NSNull(), "umwandlung_je_tag": NSNull()])
        XCTAssertNil(aus["umwandlung_nachtfenster"] as? String, "\(aus)")
        for _ in 0..<10 where element(app, "umwandler_fenster_von").exists { try await Task.sleep(for: .seconds(1)) }
        XCTAssertFalse(element(app, "umwandler_fenster_von").exists, "Fenster aus")
        try await einstellungenZuruecksetzen(server)

        // Ohne verwalten: nur lesen
        guard let ohne = env["FILMHORT_UMWANDELN_OHNE_VERWALTEN"] else { return }
        app.terminate()
        let app2 = try await starte(ohne, halten: true)
        try await warteAufServer()
        try await oeffneAuftraege(app2)
        // tvOS gibt die Kennung des Abschnittskopfs im lesenden Abschnitt nicht heraus; die Zeilen darunter schon
        let abschnitt = finde(app2, "umwandler_nachtfenster", timeout: 20) || element(app2, "umwandler_einstellungen").exists
        if !abschnitt {
            let ids = app2.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier).filter { !$0.isEmpty }
            print("UMWANDLER sichtbare Kennungen: \(ids)")
        }
        XCTAssertTrue(abschnitt, "Abschnitt Umwandler")
        XCTAssertTrue(finde(app2, "umwandler_nachtfenster"), "Nachtfenster lesend")
        XCTAssertEqual(element(app2, "umwandler_nachtfenster").elementType == .switch, false, "kein Schalter ohne verwalten")
        try await steuerung("GET", "/umwandler/einstellungen", status: 403)
    }

    /// Server-Sitzung 33: einem Umwandler fehlt ffmpeg (`POST /attrappe/ohne-ffmpeg`). Die Auftragsliste nennt ihn in der
    /// Warteschlange (`Auftragsuebersicht.umwandler`), die Server-Seite zeigt den Grund `umwandler_ohne_werkzeug` aus
    /// `GET /gesundheit`.
    func testUmwandlerOhneFfmpeg() async throws {
        guard let server = env["FILMHORT_UMWANDELN"] else { throw XCTSkip("FILMHORT_UMWANDELN fehlt (umwandeln-attrappe)") }
        let app = try await starte(server, halten: true)
        try await post("\(server)/attrappe/ohne-ffmpeg")
        try await warteAufServer()
        try await oeffneAuftraege(app)
        XCTAssertTrue(finde(app, "umwandler_ohne_werkzeug", timeout: 20), "Hinweis in der Warteschlange")
        print("UMWANDELN ohne ffmpeg: \(element(app, "umwandler_ohne_werkzeug").label)")
        let u = try await steuerung("GET", "/umwandler/uebersicht")
        let l = (u["umwandler"] as? [[String: Any]]) ?? []
        XCTAssertEqual(l.first?["fehlt"] as? [String], ["ffmpeg"], "\(u)")
        XCTAssertNotNil(u["hinweis"] as? String)
        try await steuerung("POST", "/ansicht", ["bildschirm": "server_stand"])
        XCTAssertTrue(finde(app, "server_hinweis:umwandler_ohne_werkzeug", timeout: 20), "Hinweis auf der Server-Seite")
        let s = try await steuerung("GET", "/server/stand")
        let g = (s["gruende"] as? [[String: Any]]) ?? []
        XCTAssertEqual(g.first?["code"] as? String, "umwandler_ohne_werkzeug", "\(s)")
        XCTAssertEqual(s["status"] as? String, "eingeschraenkt")
    }

    func testFehlgeschlageneWiederholen() async throws {
        guard let server = env["FILMHORT_UMWANDELN"] else { throw XCTSkip("FILMHORT_UMWANDELN fehlt (umwandeln-attrappe)") }
        let app = try await starte(server, halten: true)
        try await post("\(server)/attrappe/fehler")
        try await warteAufServer()
        try await oeffneAuftraege(app)
        XCTAssertTrue(finde(app, "auftrag:auf-90"), "Auftrag mit ergebnis_unstimmig")
        let zeile = element(app, "auftrag:auf-90").label
        print("UMWANDELN Fehler: \(zeile)")
        XCTAssertTrue(zeile.contains("Fuge 3") && zeile.contains("Ton 1"), "Einzelheiten der Selbstpruefung: \(zeile)")
        // Meldungen in der Sprache der App, Einzelheiten und wiederholbar ueber die Steuerung
        let l = try await steuerung("GET", "/auftraege")
        let alle = (l["eintraege"] as? [[String: Any]]) ?? []
        func eintrag(_ id: String) -> [String: Any] { alle.first { $0["auftrag_id"] as? String == id } ?? [:] }
        XCTAssertEqual(eintrag("auf-90")["meldung_code"] as? String, "ergebnis_unstimmig")
        XCTAssertEqual((eintrag("auf-90")["einzelheiten"] as? [String])?.count, 3, "\(eintrag("auf-90"))")
        XCTAssertEqual(eintrag("auf-91")["meldung_code"] as? String, "platz_knapp")
        XCTAssertTrue((eintrag("auf-91")["meldung"] as? String ?? "").contains("3 GB"), "\(eintrag("auf-91"))")
        XCTAssertEqual(eintrag("auf-92")["meldung_code"] as? String, "dvd_unlesbar")
        for id in ["auf-90", "auf-91", "auf-92", "auf-93"] { XCTAssertEqual(eintrag(id)["wiederholbar"] as? Bool, true, id) }
        for id in ["auf-1", "auf-2"] { XCTAssertEqual(eintrag(id)["wiederholbar"] as? Bool, false, id) }
        XCTAssertFalse(element(app, "auftrag_wiederholen:auf-1").exists, "fertige nicht wiederholen")
        // Wiederholen mit der Eingabe der Plattform
        try await druecke(app, "auftrag_wiederholen:auf-90")
        var neu: [String: Any]?
        for _ in 0..<15 where neu == nil {
            try await Task.sleep(for: .seconds(1))
            let n = try await steuerung("GET", "/auftraege")
            neu = (n["eintraege"] as? [[String: Any]])?.first { $0["titel_id"] as? String == "tit-2006" && $0["status"] as? String == "wartet" }
        }
        let id = try XCTUnwrap(neu?["auftrag_id"] as? String, "neuer Auftrag fuer tit-2006")
        XCTAssertEqual(neu?["eigen"] as? Bool, true, "der neue zaehlt als eigener")
        // Der neue steht oben in der Liste (eigene zuerst); zurueckrollen hiesse auf dem iPhone das Blatt wegwischen
        let ansicht = try await steuerung("GET", "/ansicht")
        let ids = ((ansicht["elemente"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
        XCTAssertTrue(ids.contains("auftrag:\(id)"), "neuer Auftrag in der Liste: \(ids.filter { $0.hasPrefix("auftrag") })")
        XCTAssertTrue(element(app, "auftrag:auf-90").exists, "der alte bleibt")
        // Ueber die Steuerung: auf-92 wiederholen, fertigen nicht (409)
        let w = try await steuerung("POST", "/auftraege/auf-92/wiederholen")
        XCTAssertEqual((w["neu"] as? [String: Any])?["titel_id"] as? String, "tit-2003", "\(w)")
        try await steuerung("POST", "/auftraege/auf-1/wiederholen", status: 409)
    }

    func testAuftragslisteUndAbbrechen() async throws {
        guard let server = env["FILMHORT_UMWANDELN"] else { throw XCTSkip("FILMHORT_UMWANDELN fehlt (umwandeln-attrappe)") }
        let app = try await starte(server, halten: true)
        try await warteAufServer()
        let neu = try await steuerung("POST", "/auftraege", ["titel_id": "tit-2005"])
        let id = try XCTUnwrap(neu["auftrag_id"] as? String)
        try await steuerung("POST", "/ansicht", ["bildschirm": "einstellungen"])
        #if os(tvOS)
        // Der Knopf in den Einstellungen haengt an keinem Fokus der Steuerung: wie ein Klick ueber die Steuerung
        XCTAssertTrue(element(app, "auftraege").waitForExistence(timeout: 15))
        try await steuerung("POST", "/ansicht", ["aktivieren": "auftraege"])
        #else
        try await druecke(app, "auftraege")
        #endif
        XCTAssertTrue(finde(app, "auftrag:\(id)"), "eigener Auftrag")
        XCTAssertTrue(finde(app, "auftrag:auf-2"), "fremder laufender Auftrag")
        XCTAssertTrue(finde(app, "auftrag:auf-1"), "fremder fertiger Auftrag")
        XCTAssertFalse(element(app, "auftrag_abbrechen:auf-2").exists, "fremde nicht abbrechen")
        print("UMWANDELN Liste: \(element(app, "auftrag:\(id)").label) | \(element(app, "auftrag:auf-2").label)")
        #if os(tvOS)
        // Bestaetigungsdialog mit der Fernbedienung ist unhandlich: abbrechen wie ein bestaetigter Klick ueber die Steuerung
        try await steuerung("POST", "/ansicht", ["aktivieren": "auftrag_abbrechen:\(id)"])
        #else
        try await druecke(app, "auftrag_abbrechen:\(id)")
        let ja = element(app, "auftrag_abbrechen_ja")
        XCTAssertTrue(ja.waitForExistence(timeout: 10), "Bestaetigung")
        #if os(iOS)
        ja.tap()
        #else
        ja.click()
        #endif
        #endif
        for _ in 0..<10 where element(app, "auftrag_abbrechen:\(id)").exists { try await Task.sleep(for: .seconds(1)) }
        let l = try await steuerung("GET", "/auftraege")
        let eigen = (l["eintraege"] as? [[String: Any]])?.first { $0["auftrag_id"] as? String == id }
        XCTAssertEqual(eigen?["status"] as? String, "abgebrochen", "\(eigen ?? [:])")
        XCTAssertFalse(element(app, "auftrag_abbrechen:\(id)").exists, "Knopf weg")
    }
}

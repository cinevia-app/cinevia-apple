import XCTest

/// Serverwahl (Stufe A, Auftrag Engine 13) mit Touch gegen zwei lokale Server: den Demo-Server und einen lokal gebauten
/// Server ab 0.2.0 (Submodul, etwa "Ferienhaus (Test)" auf 8798, Token mit lesen/abspielen). Einstellungen > Server
/// waehlen: beide mit Ampel, Wechseln zeigt die Titel des zweiten (keine des ersten), Entfernen fragt nach (Abbrechen
/// laesst ihn stehen), Bestaetigen entfernt ihn und die Mediathek zeigt wieder den Demo-Server. Tokens nur im Speicher
/// (`-server2`), am Server aendert sich nichts.
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_SERVER2=http://127.0.0.1:8798 \
///       TEST_RUNNER_FILMHORT_SERVER2_TOKEN=<token> xcodebuild test … -only-testing:Cinevia-iOS-UITests/ServerwahlTests
@MainActor
final class ServerwahlTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_885

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func beginnt(_ app: XCUIApplication, _ praefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", praefix))
    }

    /// Steuerung der App lesen (GET /ansicht), fuer Bildschirm und Elemente
    func ansicht() -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/ansicht")!, timeoutInterval: 20)
        r.setValue("Bearer wahl", forHTTPHeaderField: "Authorization")
        var daten: Data?
        let fertig = expectation(description: "ansicht")
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 25)
        return daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func ids(_ a: [String: Any]) -> [String] { (a["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }

    /// Bis das Element sichtbar und antippbar ist, nach oben wischen
    func rolleZu(_ app: XCUIApplication, _ e: XCUIElement, max: Int = 10) -> XCUIElement {
        var n = 0
        while !(e.exists && e.isHittable), n < max { app.swipeUp(velocity: .slow); n += 1 }
        return e
    }

    func serverWahlOeffnen(_ app: XCUIApplication) {
        // Auf dem iPhone sitzt der Knopf auf der Auswahl: zurueck, bis er antippbar ist (wie MetadatenTests)
        let einst = element(app, "einstellungen")
        var n = 0
        while app.navigationBars.buttons.element(boundBy: 0).exists, !einst.isHittable, n < 4 {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 0.8)
            n += 1
        }
        XCTAssertTrue(einst.waitForExistence(timeout: 10), "Einstellungen-Knopf")
        einst.tap()
        let knopf = rolleZu(app, element(app, "server_wahl_oeffnen"))
        XCTAssertTrue(knopf.waitForExistence(timeout: 10), "Server waehlen in den Einstellungen")
        knopf.tap()
        XCTAssertTrue(element(app, "server_hinzufuegen").waitForExistence(timeout: 10), "Bildschirm Server")
    }

    func testWechselnUndEntfernen() throws {
        guard let demo = env["FILMHORT_DEMO"], let zweiter = env["FILMHORT_SERVER2"], let token2 = env["FILMHORT_SERVER2_TOKEN"] else {
            throw XCTSkip("FILMHORT_DEMO, FILMHORT_SERVER2 und FILMHORT_SERVER2_TOKEN fehlen (zwei lokale Server, nie der Pi)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-server2", zweiter,
                               "-server2-token", token2, "-einrichtung-hinweise", "aus", "-wiederherstellen", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", "wahl"]
        app.launch()
        let kachel = NSPredicate(format: "identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:'")
        XCTAssertTrue(app.descendants(matching: .any).matching(kachel).firstMatch.waitForExistence(timeout: 30), "Mediathek des Demo-Servers")
        let vorher = Set(ids(ansicht()).filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") })

        // Einstellungen > Server waehlen: beide gekoppelten Server mit Ampel
        serverWahlOeffnen(app)
        XCTAssertEqual(beginnt(app, "server_wahl:").count, 2, "zwei gekoppelte Server")
        XCTAssertEqual(ansicht()["bildschirm"] as? String, "server_wahl")
        let wechseln = beginnt(app, "server_umschalten:").firstMatch
        XCTAssertTrue(wechseln.waitForExistence(timeout: 5), "Wechseln zum zweiten Server")
        let ziel = String(wechseln.identifier.dropFirst("server_umschalten:".count))
        // Ampel des zweiten: einmal geprobt (gruen), steht in den Details der Steuerung
        let gruen = expectation(for: NSPredicate { _, _ in
            (self.ansicht()["elemente"] as? [[String: Any]] ?? []).contains {
                ($0["id"] as? String) == "server_wahl:" + ziel && (($0["details"] as? String) ?? "").contains("gruen")
            }
        }, evaluatedWith: nil)
        wait(for: [gruen], timeout: 15)
        wechseln.tap()

        // Mediathek des zweiten: andere Titel, keiner des Demo-Servers
        XCTAssertTrue(app.descendants(matching: .any).matching(kachel).firstMatch.waitForExistence(timeout: 30), "Mediathek des zweiten Servers")
        Thread.sleep(forTimeInterval: 2)
        let a = ansicht()
        XCTAssertEqual(a["bildschirm"] as? String, "mediathek")
        let nachher = Set(ids(a).filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") })
        XCTAssertFalse(nachher.isEmpty, "Titel des zweiten Servers")
        XCTAssertTrue(nachher.isDisjoint(with: vorher), "keine Titel des Demo-Servers: \(nachher.intersection(vorher))")
        print("SERVERWAHL vorher \(vorher.sorted().prefix(4)) nachher \(nachher.sorted())")

        // Entfernen des aktiven: Abbrechen laesst ihn stehen
        serverWahlOeffnen(app)
        let entfernen = rolleZu(app, element(app, "server_entfernen:" + ziel))
        XCTAssertTrue(entfernen.exists, "Entfernen des zweiten")
        entfernen.tap()
        let ja = element(app, "server_entfernen_bestaetigen")
        XCTAssertTrue(ja.waitForExistence(timeout: 5), "Rueckfrage")
        // Abbrechen: der Knopf (Kennung) oder, wenn das System ihn als Tippen daneben zeigt, oben auf den Bildschirm
        let abbrechen = element(app, "server_entfernen_abbrechen")
        if abbrechen.exists, abbrechen.isHittable { abbrechen.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap() }
        XCTAssertTrue(ja.waitForNonExistence(timeout: 5))
        XCTAssertEqual(beginnt(app, "server_wahl:").count, 2, "nach Abbrechen noch zwei")

        // Bestaetigen: entfernt, die Mediathek zeigt wieder den Demo-Server
        rolleZu(app, element(app, "server_entfernen:" + ziel)).tap()
        XCTAssertTrue(ja.waitForExistence(timeout: 5))
        ja.tap()
        let zurueck = expectation(for: NSPredicate { _, _ in
            let a = self.ansicht()
            return a["bildschirm"] as? String == "mediathek"
                && !Set(self.ids(a).filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") }).isDisjoint(with: vorher)
        }, evaluatedWith: nil)
        wait(for: [zurueck], timeout: 30)
        serverWahlOeffnen(app)
        XCTAssertEqual(beginnt(app, "server_wahl:").count, 1, "nur noch der Demo-Server")
        XCTAssertFalse(element(app, "server_wahl:" + ziel).exists)
    }

    /// POST an die Steuerung (link_oeffnen), Antwort als JSON
    func link(_ url: String) -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/link")!, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("Bearer wahl", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["url": url])
        var daten: Data?
        let fertig = expectation(description: "link")
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 35)
        return daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// Stufe B: Links mit server=<server_id> schalten um; laeuft eine Wiedergabe, fragt die App (Abbrechen laesst alles,
    /// Wechseln beendet die Wiedergabe und oeffnet den Titel auf dem anderen Server); ein fremder Server ist 404.
    func testLinkMitServer() throws {
        guard let demo = env["FILMHORT_DEMO"], let zweiter = env["FILMHORT_SERVER2"], let token2 = env["FILMHORT_SERVER2_TOKEN"] else {
            throw XCTSkip("FILMHORT_DEMO, FILMHORT_SERVER2 und FILMHORT_SERVER2_TOKEN fehlen (zwei lokale Server, nie der Pi)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-server2", zweiter,
                               "-server2-token", token2, "-einrichtung-hinweise", "aus", "-wiederherstellen", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", "wahl"]
        app.launch()
        let kachel = NSPredicate(format: "identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:'")
        XCTAssertTrue(app.descendants(matching: .any).matching(kachel).firstMatch.waitForExistence(timeout: 30), "Mediathek des Demo-Servers")
        // Kennung des zweiten Servers aus der Ansicht des Bildschirms Server (server_umschalten:<schluessel>)
        // URL-Schema der App (PRODUKT_URL_SCHEMA, Produktname klein; Arbeitstitel)
        let schema = env["FILMHORT_SCHEMA"] ?? "cinevia"
        var zweitID = ""
        for _ in 0..<10 where zweitID.isEmpty {
            var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/server")!, timeoutInterval: 20)
            r.setValue("Bearer wahl", forHTTPHeaderField: "Authorization")
            var daten: Data?
            let fertig = expectation(description: "server")
            URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
            wait(for: [fertig], timeout: 25)
            let l = (daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["server"] as? [[String: Any]]) ?? []
            zweitID = l.first { $0["herkunft"] as? String == "weiterer" }?["server_id"] as? String ?? ""
            if zweitID.isEmpty { Thread.sleep(forTimeInterval: 1) }
        }
        XCTAssertFalse(zweitID.isEmpty, "server_id des zweiten Servers")

        // Detailseite auf dem zweiten Server: schaltet ohne Rueckfrage um
        let a = link("\(schema)://titel/tit-1?server=\(zweitID)")
        XCTAssertEqual(a["bildschirm"] as? String, "titel", "\(a)")

        // Fremder Server: 404, nichts passiert
        XCTAssertEqual(link("\(schema)://titel/tit-1?server=srv-gibt-es-nicht")["status"] as? Int, 404)

        // Wiedergabe auf dem zweiten, dann Link auf den Demo-Server: Rueckfrage
        _ = link("\(schema)://abspielen/tit-1?server=\(zweitID)&position=5")
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 30), "Wiedergabe")
        var r = link("\(schema)://titel/tit-2001?server=srv-beispiel")
        XCTAssertTrue(ids(r).contains("link_wechseln"), "Rueckfrage: \(ids(r))")
        let abbrechen = element(app, "link_abbrechen")
        XCTAssertTrue(abbrechen.waitForExistence(timeout: 10), "Rueckfrage auf dem Bildschirm")
        abbrechen.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(ansicht()["bildschirm"] as? String, "wiedergabe", "Abbrechen: Wiedergabe laeuft weiter")
        r = link("\(schema)://titel/tit-2001?server=srv-beispiel")
        let wechseln = element(app, "link_wechseln")
        XCTAssertTrue(wechseln.waitForExistence(timeout: 10))
        wechseln.tap()
        var bildschirm = ""
        for _ in 0..<20 where bildschirm != "titel" {
            Thread.sleep(forTimeInterval: 0.5)
            bildschirm = ansicht()["bildschirm"] as? String ?? ""
        }
        XCTAssertEqual(bildschirm, "titel", "Wechseln oeffnet den Titel auf dem Demo-Server")
    }
}

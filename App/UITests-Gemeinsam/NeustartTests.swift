import XCTest

/// Neustart mit Ansage (Auftrag Engine 26, Punkt 3) gegen `werkzeuge/aktualisierung-attrappe.py`: der Server kuendigt den
/// Neustart an, ueber der Mediathek steht "Server startet in n s neu", danach "Server startet neu …", nach der Rueckkehr
/// geht der Hinweis von selbst. Laeuft eine Wiedergabe, spielt der Server nicht ein; die Seite bietet dann "Trotz
/// laufender Wiedergabe einspielen …" an, nur nach Rueckfrage (iOS: getippt). Die Zahlen prueft
/// `werkzeuge/neustart-pruefen.py`; hier steht, was man sieht.
///
///     werkzeuge/demo-server.sh --hintergrund
///     werkzeuge/aktualisierung-attrappe.py --port 8787 --schritt 1 --neustart 5 --ansage 6 --warten 3 &
///     TEST_RUNNER_FILMHORT_NEUSTART=http://127.0.0.1:8787 xcodebuild test … -only-testing:Cinevia-iOS-UITests/NeustartTests
@MainActor
final class NeustartTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47896
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func attrappe(_ adresse: String, _ pfad: String) async throws {
        var r = URLRequest(url: URL(string: adresse + pfad)!, timeoutInterval: 10)
        r.httpMethod = "POST"
        _ = try? await URLSession.shared.data(for: r)
    }

    @discardableResult
    func steuerung(_ methode: String, _ pfad: String, _ koerper: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 60)
        r.httpMethod = methode
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let koerper {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
        }
        var letzter = ""
        for _ in 0..<20 {
            do {
                let (d, _) = try await URLSession.shared.data(for: r)
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                letzter = "\(error)"
                try await Task.sleep(for: .seconds(1))
            }
        }
        XCTFail("Steuerung nicht erreichbar: \(letzter)")
        return [:]
    }

    func starte(_ server: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "start", "-server", server, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token, "-neustart-takt", "1",
                               "-verbindung-abstand", "0.25"]
        app.launch()
        return app
    }

    /// Erste Kachel des Katalogs
    func kachel(_ app: XCUIApplication) -> XCUIElement {
        let p = NSPredicate(format: "identifier BEGINSWITH 'tit-' OR identifier BEGINSWITH 'serie:' OR identifier BEGINSWITH 'weiterschauen:'")
        return app.descendants(matching: .any).matching(p).firstMatch
    }

    /// Die Seite liest Server und Angebot (wie auf dem Bildschirm), bis die Fassung angeboten ist
    func angebot() async throws -> String? {
        try await steuerung("GET", "/server")
        for _ in 0..<10 {
            let a = try await steuerung("GET", "/server/aktualisierung?jetzt=true")
            if a["zustand"] as? String == "verfuegbar", let v = (a["verfuegbar"] as? [String: Any])?["version"] as? String { return v }
            try await Task.sleep(for: .seconds(1.5))
        }
        return nil
    }

    func testAnsageUeberDerMediathek() async throws {
        guard let server = env["FILMHORT_NEUSTART"] else { throw XCTSkip("FILMHORT_NEUSTART fehlt (aktualisierung-attrappe)") }
        try await attrappe(server, "/attrappe/zuruecksetzen")
        let app = starte(server)
        XCTAssertTrue(kachel(app).waitForExistence(timeout: 30), "Kacheln der Mediathek")
        guard let v = try await angebot() else { return XCTFail("kein Angebot der Attrappe") }
        let r = try await steuerung("POST", "/server/aktualisierung/einspielen", ["version": v])
        XCTAssertEqual(r["zustand"] as? String, "laeuft", "\(r)")
        let hinweis = element(app, "neustart_angekuendigt")
        XCTAssertTrue(hinweis.waitForExistence(timeout: 20), "Hinweis ueber der Mediathek")
        print("NEUSTART Hinweis: \(hinweis.label)")
        XCTAssertTrue(kachel(app).exists, "Kacheln bleiben")
        // Waehrend des Neustarts keine Leiste "Server nicht erreichbar": der Hinweis sagt, warum
        try await Task.sleep(for: .seconds(8))
        if hinweis.exists {
            print("NEUSTART waehrenddessen: \(hinweis.label)")
            XCTAssertFalse(element(app, "verbindung-leiste").exists, "keine zweite Leiste")
        }
        let fort = NSPredicate(format: "exists == false")
        let e = expectation(for: fort, evaluatedWith: hinweis)
        await fulfillment(of: [e], timeout: 60)
        XCTAssertTrue(kachel(app).exists, "Mediathek nach dem Neustart")
        let n = (try await steuerung("GET", "/verbindung")["neustart"] as? [String: Any]) ?? [:]
        XCTAssertEqual(n["wieder_da"] as? Int, 1, "\(n)")
    }

    #if os(iOS)
    func testTrotzLaufenderWiedergabeNurNachRueckfrage() async throws {
        guard let server = env["FILMHORT_NEUSTART"] else { throw XCTSkip("FILMHORT_NEUSTART fehlt (aktualisierung-attrappe)") }
        try await attrappe(server, "/attrappe/zuruecksetzen")
        try await attrappe(server, "/attrappe/stream?laeuft=ja")
        let app = starte(server)
        XCTAssertTrue(kachel(app).waitForExistence(timeout: 30), "Kacheln der Mediathek")
        guard let v = try await angebot() else { return XCTFail("kein Angebot der Attrappe") }
        // Erster Versuch: der Server wartet auf das Ende des Streams und gibt auf
        try await steuerung("POST", "/server/aktualisierung/einspielen", ["version": v])
        var a: [String: Any] = [:]
        for _ in 0..<20 {
            a = try await steuerung("GET", "/server/aktualisierung")
            if a["zustand"] as? String == "fehlgeschlagen" { break }
            try await Task.sleep(for: .seconds(1.2))
        }
        XCTAssertEqual(a["grund"] as? String, "stream_laeuft", "\(a)")
        // Die Seite bietet "trotzdem" an, mit Rueckfrage
        try await steuerung("POST", "/ansicht", ["bildschirm": "server_stand"])
        let knopf = element(app, "aktualisierung_trotz_stream")
        for _ in 0..<6 where !knopf.exists { app.swipeUp() }
        XCTAssertTrue(knopf.waitForExistence(timeout: 10), "Knopf Trotz laufender Wiedergabe einspielen")
        XCTAssertTrue(element(app, "aktualisierung_grund").exists, "Grund steht da")
        knopf.tap()
        let ja = element(app, "aktualisierung_trotz_bestaetigen")
        XCTAssertTrue(ja.waitForExistence(timeout: 5), "Rueckfrage")
        let vorher = (try await steuerung("GET", "/server/aktualisierung")["zustand"] as? String) ?? "?"
        XCTAssertEqual(vorher, "fehlgeschlagen", "ohne Bestaetigung laeuft nichts")
        ja.tap()
        // Jetzt laeuft es, der Neustart wird angesagt
        XCTAssertTrue(element(app, "neustart_angekuendigt").waitForExistence(timeout: 20), "Ansage nach trotz_stream")
        try await attrappe(server, "/attrappe/stream?laeuft=nein")
    }
    #endif
}

import XCTest

/// Server weg und wieder da (Auftrag Engine 12, Punkt 1) gegen `werkzeuge/verbindung-attrappe.py`: Port zu, die
/// Mediathek bleibt mit ihren Kacheln bedienbar, die stille Leiste "Server nicht erreichbar, versuche es wieder" steht,
/// die Detailseite kommt aus dem Zwischenspeicher; Port auf, die Leiste geht von selbst. Kaltstart ohne Server: Kacheln
/// und Weiterschauen von der Platte, mit Leiste. Die App probt mit `-verbindung-abstand 0.25` viermal so oft (0,5 … 15 s).
///
///     werkzeuge/demo-server.sh --hintergrund
///     werkzeuge/verbindung-attrappe.py &                     # App 8790, Steuerung der Attrappe 8791
///     TEST_RUNNER_FILMHORT_VERBINDUNG=http://127.0.0.1:8790 TEST_RUNNER_FILMHORT_VERBINDUNG_STEUER=http://127.0.0.1:8791 \
///       xcodebuild test … -only-testing:Cinevia-iOS-UITests/VerbindungTests
@MainActor
final class VerbindungTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47896
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func attrappe(_ steuer: String, _ pfad: String) async throws {
        var r = URLRequest(url: URL(string: steuer + pfad)!, timeoutInterval: 10)
        r.httpMethod = "POST"
        _ = try await URLSession.shared.data(for: r)
    }

    @discardableResult
    func steuerung(_ methode: String, _ pfad: String, _ koerper: [String: String]? = nil) async throws -> [String: Any] {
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
                               "-steuerung-port", String(port), "-steuerung-token", token, "-verbindung-abstand", "0.25"]
        app.launch()
        return app
    }

    /// Erste Kachel des Katalogs (Filme tit-…, Serien serie:…) oder von Weiterschauen
    func kachel(_ app: XCUIApplication) -> XCUIElement {
        let p = NSPredicate(format: "identifier BEGINSWITH 'tit-' OR identifier BEGINSWITH 'serie:' OR identifier BEGINSWITH 'weiterschauen:'")
        return app.descendants(matching: .any).matching(p).firstMatch
    }

    func verbindung() async throws -> String { try await steuerung("GET", "/verbindung")["zustand"] as? String ?? "?" }

    func testServerWegUndWiederDa() async throws {
        guard let server = env["FILMHORT_VERBINDUNG"], let steuer = env["FILMHORT_VERBINDUNG_STEUER"] else {
            throw XCTSkip("FILMHORT_VERBINDUNG/_STEUER fehlen (verbindung-attrappe)")
        }
        try await attrappe(steuer, "/da")
        let app = starte(server)
        XCTAssertTrue(kachel(app).waitForExistence(timeout: 30), "Kacheln der Mediathek")
        // Detailseite einmal laden (fuer den Zwischenspeicher), zurueck in die Mediathek
        try await steuerung("POST", "/ansicht", ["titel_id": "tit-2001"])
        XCTAssertTrue(element(app, "abspielen:dat-2001").waitForExistence(timeout: 15), "Detailseite")
        try await steuerung("POST", "/ansicht", ["bildschirm": "mediathek"])
        XCTAssertTrue(kachel(app).waitForExistence(timeout: 10))

        // Server weg: die naechste Anfrage scheitert (hier eine Probe ueber die Steuerung)
        try await attrappe(steuer, "/weg")
        try await steuerung("GET", "/verbindung?pruefen=true")
        let leiste = element(app, "verbindung-leiste")
        XCTAssertTrue(leiste.waitForExistence(timeout: 10), "Leiste")
        print("VERBINDUNG Leiste: \(leiste.label)")
        XCTAssertTrue(kachel(app).exists, "Kacheln bleiben")
        let z = try await verbindung()
        XCTAssertTrue(z == "getrennt" || z == "pruefe", z)
        // Detailseite aus dem Zwischenspeicher
        try await steuerung("POST", "/ansicht", ["titel_id": "tit-2001"])
        XCTAssertTrue(element(app, "abspielen:dat-2001").waitForExistence(timeout: 10), "Detailseite ohne Server")
        XCTAssertFalse(element(app, "fehler").exists, "keine Fehlermeldung")
        try await steuerung("POST", "/ansicht", ["bildschirm": "mediathek"])

        // Wieder da: die Leiste geht von selbst (Proben alle hoechstens 15 s)
        try await attrappe(steuer, "/da")
        let weg = NSPredicate(format: "exists == false")
        let e = expectation(for: weg, evaluatedWith: leiste)
        await fulfillment(of: [e], timeout: 25)
        let z2 = try await verbindung()
        XCTAssertEqual(z2, "verbunden")
        XCTAssertTrue(kachel(app).exists)

        // Kaltstart ohne Server: Kacheln und Leiste
        try await attrappe(steuer, "/weg")
        app.terminate()
        let neu = starte(server)
        XCTAssertTrue(kachel(neu).waitForExistence(timeout: 30), "Kacheln von der Platte")
        XCTAssertTrue(element(neu, "verbindung-leiste").waitForExistence(timeout: 15), "Leiste beim Kaltstart")
        let w = try await steuerung("GET", "/ansicht")
        let ids = ((w["elemente"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
        print("VERBINDUNG Kaltstart: \(ids.filter { $0.hasPrefix("weiterschauen:") }.count) Weiterschauen, \(ids.count) Elemente")
        try await attrappe(steuer, "/da")
        let e2 = expectation(for: weg, evaluatedWith: element(neu, "verbindung-leiste"))
        await fulfillment(of: [e2], timeout: 25)
    }
}

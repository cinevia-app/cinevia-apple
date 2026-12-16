import XCTest

/// Datei in Bewegung (Auftrag Engine 26, Punkt 2) gegen `werkzeuge/verbindung-attrappe.py` mit langer Datei: waehrend
/// der Wiedergabe antwortet der Stream `503 datei_in_bewegung`; ueber dem Bild steht "Datei wird verschoben", kein
/// Fehler, danach spielt es an der Stelle weiter. Kommt danach `404`, schliesst die Wiedergabe und die Mediathek sagt,
/// dass die Datei nicht mehr da ist. Die Zahlen prueft `werkzeuge/bewegung-pruefen.py`; hier steht, was man sieht.
///
///     werkzeuge/demo-server.sh --hintergrund
///     werkzeuge/verbindung-attrappe.py --lange-datei Testdaten/lang_h264_aac.mkv --drossel 16000 &
///     TEST_RUNNER_FILMHORT_VERBINDUNG=http://127.0.0.1:8790 TEST_RUNNER_FILMHORT_VERBINDUNG_STEUER=http://127.0.0.1:8791 \
///       xcodebuild test … -only-testing:Cinevia-iOS-UITests/BewegungTests
@MainActor
final class BewegungTests: XCTestCase {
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

    /// Wartet, bis die Wiedergabe laeuft und mindestens an `ab` steht
    func spielt(ab: Double, sekunden: Int = 30) async throws -> [String: Any] {
        var z: [String: Any] = [:]
        for _ in 0..<sekunden {
            z = try await steuerung("GET", "/zustand")
            if z["status"] as? String == "spielt", (z["position"] as? Double ?? 0) >= ab - 1 { return z }
            try await Task.sleep(for: .seconds(1.1))
        }
        return z
    }

    func testDateiWirdVerschobenUndIstDannWeg() async throws {
        guard let server = env["FILMHORT_VERBINDUNG"], let steuer = env["FILMHORT_VERBINDUNG_STEUER"] else {
            throw XCTSkip("FILMHORT_VERBINDUNG/_STEUER fehlen (verbindung-attrappe)")
        }
        try await attrappe(steuer, "/da")
        try await attrappe(steuer, "/bewegen/ende")
        // Die Wiedergabe meldet einen Stand fuer tit-2001; der Demo-Server hat dort keinen, und andere Tests erwarten
        // die Reihe Weiterschauen wie im Katalog: am Ende wieder loeschen (auch wenn der Test scheitert)
        addTeardownBlock { [server] in
            try? await Task.sleep(for: .seconds(2))
            var r = URLRequest(url: URL(string: server + "/api/v1/fortschritt/tit-2001")!, timeoutInterval: 10)
            r.httpMethod = "DELETE"
            r.setValue("Bearer demo", forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: r)
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token]
        app.launch()
        try await steuerung("POST", "/wiedergabe", ["titel_id": "tit-2001", "position": 30])
        let z = try await spielt(ab: 30)
        XCTAssertEqual(z["status"] as? String, "spielt", "\(z)")
        guard (z["dauer"] as? Double ?? 0) > 200 else {
            try await steuerung("POST", "/befehle", ["befehl": "stopp"])
            throw XCTSkip("Attrappe ohne --lange-datei (Dauer \(z["dauer"] ?? "?") s)")
        }

        // In Bewegung: Sprung an eine neue Stelle braucht einen neuen Bereich, der Stream antwortet 503
        try await attrappe(steuer, "/bewegen?datei=dat-2001&sekunden=8&danach=weiter")
        try await steuerung("POST", "/befehle", ["befehl": "springen", "position": 150])
        let hinweis = element(app, "datei_in_bewegung")
        XCTAssertTrue(hinweis.waitForExistence(timeout: 8), "Hinweis ueber dem Bild")
        print("BEWEGUNG Hinweis: \(hinweis.label)")
        XCTAssertFalse(element(app, "fehler").exists, "kein Fehler")
        let fort = NSPredicate(format: "exists == false")
        let e = expectation(for: fort, evaluatedWith: hinweis)
        await fulfillment(of: [e], timeout: 20)
        let z2 = try await spielt(ab: 150)
        XCTAssertEqual(z2["status"] as? String, "spielt", "\(z2)")
        XCTAssertEqual(z2["datei_id"] as? String, "dat-2001")

        // Endgueltig weg: 404 nach der Bewegung, zurueck zur Mediathek mit Meldung
        // 12 s: die Abfrage der Oberflaeche braucht waehrend der Wiedergabe selbst einige Sekunden
        try await attrappe(steuer, "/bewegen?datei=dat-2001&sekunden=12&danach=weg")
        // an eine Stelle, die noch nicht gelesen ist (Bloecke um 60 s hat die Engine vom Anfang noch im Speicher)
        try await steuerung("POST", "/befehle", ["befehl": "springen", "position": 215])
        XCTAssertTrue(hinweis.waitForExistence(timeout: 10), "Hinweis vor dem 404")
        let meldung = element(app, "datei_weg")
        XCTAssertTrue(meldung.waitForExistence(timeout: 30), "Meldung in der Mediathek")
        print("BEWEGUNG Meldung: \(meldung.label)")
        let z3 = try await steuerung("GET", "/zustand")
        XCTAssertEqual(z3["status"] as? String, "leer", "\(z3)")
        try await attrappe(steuer, "/bewegen/ende")
        app.terminate()
    }
}

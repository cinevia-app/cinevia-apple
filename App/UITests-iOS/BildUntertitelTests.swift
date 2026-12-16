import XCTest

/// Bilduntertitel vom Server (`format=bilder`) mit Touch: in der Spurliste wie Textspuren waehlen, das Bild liegt ueber dem
/// Video. Gegen die Attrappe vor dem Demo-Server (werkzeuge/bilder-quellen-attrappe.py: Spur 3 VobSub, Spur 4 PGS
/// erzwungen, PNG je Nummer, haelt jedes Bild 150 ms auf); Zahlen ueber die Steuerung (diagnose_lesen) und die Attrappe.
///
///     werkzeuge/demo-server.sh --hintergrund
///     werkzeuge/bilder-quellen-attrappe.py --verzoegerung 150 &
///     TEST_RUNNER_FILMHORT_BILDER=http://127.0.0.1:8792 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS \
///       -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/BildUntertitelTests
@MainActor
final class BildUntertitelTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_894

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func anfrage(_ url: URL, methode: String = "GET", koerper: [String: Any]? = nil, token: String? = "t") throws -> [String: Any] {
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = methode
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let koerper {
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var daten: Data?
        let fertig = expectation(description: url.path)
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 20)
        return try XCTUnwrap(daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, url.path)
    }

    func steuerung(_ pfad: String, _ koerper: [String: Any]? = nil) throws -> [String: Any] {
        try anfrage(URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, methode: koerper == nil ? "GET" : "POST", koerper: koerper)
    }

    func testServerBilderWaehlen() throws {
        guard let attrappe = env["FILMHORT_BILDER"] else { throw XCTSkip("FILMHORT_BILDER fehlt (bilder-quellen-attrappe.py)") }
        _ = try anfrage(URL(string: attrappe + "/attrappe/zuruecksetzen")!, methode: "POST", koerper: [:], token: nil)
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", attrappe, "-server-token", "demo", "-steuerung-port", String(port), "-steuerung-token", "t",
                               "-einrichtung-hinweise", "aus", "-diagnose"]
        app.launch()
        // Bis die Mediathek steht (Steuerung antwortet erst nach dem Start)
        var bildschirm = ""
        for _ in 0..<60 where bildschirm != "mediathek" {
            Thread.sleep(forTimeInterval: 0.5)
            bildschirm = (try? steuerung("/ansicht"))?["bildschirm"] as? String ?? ""
        }
        XCTAssertEqual(bildschirm, "mediathek")
        _ = try steuerung("/wiedergabe", ["titel_id": "tit-2102"])
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 30), "Wiedergabe")

        // Vor der Wahl laedt die App weder Zeitplan noch Bilder (Pi-schonend)
        Thread.sleep(forTimeInterval: 1.5)
        var stand = try anfrage(URL(string: attrappe + "/attrappe/stand")!, token: nil)
        XCTAssertEqual(stand["zeitplaene"] as? Int, 0, "\(stand)")
        XCTAssertEqual(stand["bilder"] as? Int, 0, "\(stand)")

        // Spurliste: beide Server-Spuren, waehlbar wie Textspuren
        // Spurliste ueber die Steuerung einblenden (ein Tippen auf "spuren" trifft im Simulator die Touchflaeche darunter,
        // SpulGestenTests); gewaehlt wird dann mit dem Finger
        _ = try steuerung("/befehle", ["befehl": "pause"])
        _ = try steuerung("/ansicht", ["aktivieren": "spuren"])
        let spur = element(app, "spur:10003")
        _ = spur.waitForExistence(timeout: 10)
        XCTAssertTrue(spur.exists, "Server-Spur VobSub in der Liste")
        XCTAssertTrue(element(app, "spur:10004").exists, "Server-Spur PGS in der Liste")
        XCTAssertTrue(spur.isEnabled)
        spur.tap()
        var gewaehlt = false
        for _ in 0..<10 where !gewaehlt {
            Thread.sleep(forTimeInterval: 0.3)
            let liste = try steuerung("/spuren")["spuren"] as? [[String: Any]] ?? []
            gewaehlt = liste.contains { $0["nummer"] as? Int == 10003 && $0["gewaehlt"] as? Bool == true }
        }
        XCTAssertTrue(gewaehlt, "gewaehlt (spuren_auflisten), Element: \(spur.isSelected)")

        // An den Anfang, damit Bilder faellig werden; dann Zahlen der Engine
        _ = try steuerung("/befehle", ["befehl": "springen", "position": 0.5])
        _ = try steuerung("/befehle", ["befehl": "weiter"])
        var d: [String: Any] = [:]
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.5)
            d = try steuerung("/diagnose")
            if d["subtitleImage"] != nil { break }
        }
        XCTAssertEqual(d["subtitleSource"] as? String, "Server-Bilder", "\(d["subtitleSource"] ?? "-")")
        XCTAssertNotNil(d["subtitleImage"], "Bild ueber dem Video")
        let s = try XCTUnwrap(d["serverSubtitles"] as? [String: Any])
        XCTAssertEqual(s["zeitplan"] as? String, "bereit")
        XCTAssertLessThanOrEqual(s["hoechstensImFlug"] as? Int ?? 9, 2)
        stand = try anfrage(URL(string: attrappe + "/attrappe/stand")!, token: nil)
        XCTAssertEqual(stand["zeitplaene"] as? Int, 1, "\(stand)")
        XCTAssertLessThanOrEqual(stand["hoechstens_gleichzeitig"] as? Int ?? 9, 2, "\(stand)")

        // Wieder aus: kein Bild
        _ = try steuerung("/untertitel", ["aus": true])
        Thread.sleep(forTimeInterval: 0.5)
        d = try steuerung("/diagnose")
        XCTAssertNil(d["subtitleImage"])
    }

    /// Server 0.3.0 liest Bildspuren aus Abbildern beim ersten Mal: `503 untertitel_wird_gelesen` mit `prozent` und
    /// `Retry-After`. Die Spur bleibt gewaehlt, die Wiedergabe zeigt den Fortschritt, die App fragt nach Retry-After
    /// wieder (nicht oefter) und zeigt danach die Bilder.
    func testServerBilderWirdGelesen() throws {
        guard let attrappe = env["FILMHORT_BILDER"] else { throw XCTSkip("FILMHORT_BILDER fehlt (bilder-quellen-attrappe.py)") }
        _ = try anfrage(URL(string: attrappe + "/attrappe/zuruecksetzen")!, methode: "POST", koerper: ["wird_gelesen": 2], token: nil)
        defer { _ = try? anfrage(URL(string: attrappe + "/attrappe/zuruecksetzen")!, methode: "POST", koerper: [:], token: nil) }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", attrappe, "-server-token", "demo", "-steuerung-port", String(port), "-steuerung-token", "t",
                               "-einrichtung-hinweise", "aus", "-diagnose"]
        app.launch()
        var bildschirm = ""
        for _ in 0..<60 where bildschirm != "mediathek" {
            Thread.sleep(forTimeInterval: 0.5)
            bildschirm = (try? steuerung("/ansicht"))?["bildschirm"] as? String ?? ""
        }
        _ = try steuerung("/wiedergabe", ["titel_id": "tit-2102", "position": 0.5])
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 30), "Wiedergabe")
        _ = try steuerung("/untertitel", ["spur": 10003])
        // Erste Antwort 503 (0 %): Hinweis ueber dem Bild, Spur bleibt gewaehlt
        XCTAssertTrue(element(app, "untertitel_wird_gelesen").waitForExistence(timeout: 5), "Hinweis wird gelesen")
        var d = try steuerung("/diagnose")
        let s = try XCTUnwrap(d["serverSubtitles"] as? [String: Any])
        XCTAssertTrue((s["zeitplan"] as? String ?? "").hasPrefix("wird gelesen"), "\(s)")
        let liste = try steuerung("/spuren")["spuren"] as? [[String: Any]] ?? []
        XCTAssertTrue(liste.contains { $0["nummer"] as? Int == 10003 && $0["gewaehlt"] as? Bool == true }, "Spur bleibt gewaehlt")
        // Nach zweimal Retry-After (2 s) bereit, Bild da, Hinweis weg; genau drei Abrufe des Zeitplans
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 0.5)
            d = try steuerung("/diagnose")
            if d["subtitleImage"] != nil { break }
        }
        XCTAssertEqual((d["serverSubtitles"] as? [String: Any])?["zeitplan"] as? String, "bereit")
        XCTAssertEqual((d["serverSubtitles"] as? [String: Any])?["wirdGelesenAnfragen"] as? Int, 2)
        XCTAssertNotNil(d["subtitleImage"], "Bild ueber dem Video")
        XCTAssertFalse(element(app, "untertitel_wird_gelesen").exists, "Hinweis weg")
        let stand = try anfrage(URL(string: attrappe + "/attrappe/stand")!, token: nil)
        XCTAssertEqual(stand["zeitplaene"] as? Int, 3, "\(stand)")
    }

}

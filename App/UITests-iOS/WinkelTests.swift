import XCTest

/// Winkelwahl in der Wiedergabe (iPhone, iPad): die Spurenliste zeigt den Abschnitt "Winkel" nur bei mehr als einem
/// Winkel, die Wiedergabe beginnt mit Winkel 1, ein Tipp auf "Winkel 2" wechselt an derselben Stelle. Medium: die
/// Winkel-Blu-ray der Pruefmedien aus dem Server-Repo (pruefen/testmedien/bdmv-winkel, H.264, zwei Winkel), ueber HTTP:
///
///     werkzeuge/range-server.py Testdaten/winkel 8651 &
///     TEST_RUNNER_FILMHORT_WINKELMEDIUM=http://127.0.0.1:8651/bdmv-winkel/ xcodebuild test -project Cinevia.xcodeproj \
///       -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/WinkelTests
///
/// Gegenprobe ohne Winkel: FILMHORT_SPULMEDIUM (eine Datei) zeigt keinen Abschnitt "Winkel".
@MainActor
final class WinkelTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_896

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func lies(_ pfad: String, _ koerper: [String: Any]? = nil) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        if let koerper {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
        }
        var daten: Data?
        let fertig = expectation(description: pfad)
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 15)
        return try XCTUnwrap(daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, pfad)
    }

    func starte(_ medium: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-oeffnen", medium, "-steuerung-port", String(port), "-steuerung-token", "t", "-einrichtung-hinweise", "aus"]
        app.launch()
        return app
    }

    /// Spurenliste ueber die Steuerung einblenden (ein Tippen auf "spuren" trifft im Simulator die Touchflaeche darunter,
    /// wie in BildUntertitelTests); gewaehlt wird dann mit dem Finger
    func oeffneSpuren(_ app: XCUIApplication) throws {
        _ = try lies("/ansicht", ["aktivieren": "spuren"])
    }

    func testWinkelWaehlen() throws {
        guard let medium = env["FILMHORT_WINKELMEDIUM"] else { throw XCTSkip("FILMHORT_WINKELMEDIUM fehlt (bdmv-winkel ueber range-server)") }
        let app = starte(medium)
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 30), "Wiedergabe")
        var d = try lies("/diagnose")
        XCTAssertEqual(d["winkelAnzahl"] as? Int, 2, "zwei Winkel")
        XCTAssertEqual(d["winkel"] as? Int, 1, "Start mit Winkel 1")

        try oeffneSpuren(app)
        let w1 = element(app, "winkel:1"), w2 = element(app, "winkel:2")
        if !w1.waitForExistence(timeout: 10) {
            let ids = app.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier).filter { !$0.isEmpty }
            print("WINKEL Elemente: \(ids)")
        }
        XCTAssertTrue(w1.exists, "Winkel 1 in der Liste")
        XCTAssertTrue(w2.exists, "Winkel 2 in der Liste")
        XCTAssertTrue(w1.isSelected, "Winkel 1 gewaehlt")
        XCTAssertFalse(element(app, "winkel:3").exists, "kein Winkel 3")
        w2.tap()

        var gewaehlt = false
        for _ in 0..<20 where !gewaehlt {
            Thread.sleep(forTimeInterval: 0.5)
            d = try lies("/diagnose")
            gewaehlt = d["winkel"] as? Int == 2
        }
        print("WINKEL nach Tipp: winkel \(d["winkel"] ?? "-") von \(d["winkelAnzahl"] ?? "-"), Fehler \(d["winkelFehler"] ?? "-")")
        XCTAssertTrue(gewaehlt, "Winkel 2 gewaehlt")
        XCTAssertTrue(element(app, "winkel:2").waitForExistence(timeout: 5), "Liste zeigt die Winkel weiter")
        XCTAssertTrue(element(app, "winkel:2").isSelected, "Winkel 2 markiert")
        // Die Wiedergabe laeuft weiter
        let p0 = try XCTUnwrap(lies("/zustand")["position"] as? Double)
        Thread.sleep(forTimeInterval: 2.2)
        let p1 = try XCTUnwrap(lies("/zustand")["position"] as? Double)
        XCTAssertGreaterThan(p1, p0, "Zeit laeuft nach dem Wechsel")
    }

    func testOhneWinkelKeinAbschnitt() throws {
        guard let medium = env["FILMHORT_SPULMEDIUM"] else { throw XCTSkip("FILMHORT_SPULMEDIUM fehlt (build/spulen/lang.mkv)") }
        let app = starte(medium)
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 30), "Wiedergabe")
        try oeffneSpuren(app)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(element(app, "winkel:1").exists, "kein Abschnitt Winkel bei einem Winkel")
        XCTAssertEqual(try lies("/diagnose")["winkelAnzahl"] as? Int, 1)
    }
}

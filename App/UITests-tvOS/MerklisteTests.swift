import XCTest

/// Merkliste mit der Siri Remote: Herz auf der Detailseite (zwischen Kopf und Fassungen), Reihe "Merkliste" in der Mediathek;
/// gegen einen Server ohne Merkliste kein Herz und keine Reihe. Der Beispielserver kann die Merkliste seit c6e8e76; einen
/// Server ohne bildet die Attrappe nach (404 "Unbekannter Pfad" auf /listen).
///
///     werkzeuge/demo-server.sh --hintergrund
///     werkzeuge/merkliste-attrappe.py --port 8796 --ohne-merkliste &
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_OHNE_MERKLISTE=http://127.0.0.1:8796 \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/MerklisteTests
@MainActor
final class MerklisteTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func starte(_ server: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "start", "-server", server, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-einrichtung-hinweise", "aus"]
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func fokus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let eigene = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return eigene.exists ? eigene.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    @discardableResult
    func druecke(_ app: XCUIApplication, _ taste: XCUIRemote.Button, _ n: Int = 1) -> String {
        for _ in 0..<n {
            remote.press(taste)
            Thread.sleep(forTimeInterval: 0.6)
        }
        let f = fokus(app)
        print("FOKUS nach \(taste.rawValue): \(f)")
        return f
    }

    /// Von der ersten Kachel (Weiterschauen: Nordlicht) auf die Detailseite
    func oeffneNordlicht(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "weiterschauen:tit-2002").waitForExistence(timeout: 30), "Weiterschauen mit Nordlicht")
        Thread.sleep(forTimeInterval: 2)
        var f = fokus(app)
        for _ in 0..<6 where f != "weiterschauen:tit-2002" { f = druecke(app, f.hasPrefix("weiterschauen:") ? .left : .down) }
        XCTAssertEqual(f, "weiterschauen:tit-2002")
        druecke(app, .select)
        let knopf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'weiter:' OR identifier BEGINSWITH 'abspielen:'")).firstMatch
        XCTAssertTrue(knopf.waitForExistence(timeout: 15), "Detailseite")
        Thread.sleep(forTimeInterval: 1)
    }

    /// Merkliste am Server vorbereiten: PUT bzw. DELETE /listen/merkliste/{id}
    func merke(_ server: String, _ id: String, _ an: Bool) {
        var r = URLRequest(url: URL(string: "\(server)/api/v1/listen/merkliste/\(id)")!, timeoutInterval: 10)
        r.httpMethod = an ? "PUT" : "DELETE"
        r.setValue("Bearer \(env["FILMHORT_DEMO_TOKEN"] ?? "demo")", forHTTPHeaderField: "Authorization")
        if an { r.httpBody = Data("{}".utf8); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let fertig = expectation(description: "merke \(id)")
        URLSession.shared.dataTask(with: r) { _, _, _ in fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 15)
    }

    func testHerzUndReihe() throws {
        guard let server = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        merke(server, "tit-2002", false)
        merke(server, "tit-2003", true)
        // Eigener Ausgangszustand: Nordlicht vorn in Weiterschauen, auch wenn ein frueherer Test tit-2001 gespielt hat
        ServerDaten.demoZuletztGesehen(server, token: env["FILMHORT_DEMO_TOKEN"] ?? "demo", titel: "tit-2002", position: 2310)
        let app = starte(server)
        XCTAssertTrue(element(app, "merkliste:tit-2003").waitForExistence(timeout: 30), "Reihe Merkliste mit dem Kartografen")
        oeffneNordlicht(app)
        let herz = element(app, "merken")
        XCTAssertTrue(herz.waitForExistence(timeout: 10), "Herz auf der Detailseite")
        let vorher = herz.value as? String ?? ""
        print("MERKEN vorher: \(vorher) / \(herz.label)")
        let start = fokus(app)
        XCTAssertTrue(start.hasPrefix("weiter:") || start.hasPrefix("abspielen:"), "erster Fokus auf Weiterschauen, nicht auf dem Herz: \(start)")
        // Neue Detailseite (Engine 51): das Herz steht rechts in der Reihe der Knoepfe
        var h = start
        for _ in 0..<4 where h != "merken" { h = druecke(app, .right) }
        XCTAssertEqual(h, "merken", "nach rechts: das Herz")
        druecke(app, .select)
        let nachher = vorher == "gemerkt" ? "nicht gemerkt" : "gemerkt"
        for _ in 0..<20 where (herz.value as? String) != nachher { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertEqual(herz.value as? String, nachher, "Herz umgeschaltet")
        XCTAssertEqual(fokus(app), "merken", "Fokus bleibt auf dem Herz")
        druecke(app, .menu)
        let kachel = element(app, "merkliste:tit-2002")
        if nachher == "gemerkt" {
            XCTAssertTrue(kachel.waitForExistence(timeout: 10), "Nordlicht in der Reihe Merkliste")
        } else {
            XCTAssertTrue(kachel.waitForNonExistence(timeout: 10), "Nordlicht nicht mehr in der Reihe")
        }
        print("MERKLISTE Reihe: " + app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'merkliste:'"))
            .allElementsBoundByIndex.map(\.identifier).joined(separator: " "))
        // Aus der Reihe: Kartograf (nie begonnen) oeffnen; der erste Fokus steht auf Abspielen, nicht auf dem Herz darueber
        var f = fokus(app)
        for _ in 0..<4 where !f.hasPrefix("merkliste:") { f = druecke(app, .down) }
        for _ in 0..<4 where f != "merkliste:tit-2003" { f = druecke(app, .right) }
        XCTAssertEqual(f, "merkliste:tit-2003", "Kachel in der Reihe Merkliste")
        druecke(app, .select)
        XCTAssertTrue(element(app, "merken").waitForExistence(timeout: 15), "Detailseite des Kartografen")
        Thread.sleep(forTimeInterval: 1)
        let erster = fokus(app)
        XCTAssertTrue(erster.hasPrefix("abspielen:"), "erster Fokus auf Abspielen: \(erster)")
        XCTAssertEqual(element(app, "merken").value as? String, "gemerkt")
    }

    func testOhneMerkliste() throws {
        guard let demo = env["FILMHORT_OHNE_MERKLISTE"] else { throw XCTSkip("FILMHORT_OHNE_MERKLISTE fehlt (merkliste-attrappe.py --ohne-merkliste)") }
        let app = starte(demo)
        oeffneNordlicht(app)
        XCTAssertFalse(element(app, "merken").exists, "Server ohne Merkliste: kein Herz")
        druecke(app, .menu)
        XCTAssertTrue(element(app, "weiterschauen:tit-2002").waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'merkliste:'")).firstMatch.exists,
                       "Server ohne Merkliste: keine Reihe")
    }
}

import XCTest

/// Serverwahl (Stufe A, Auftrag Engine 13) mit der Siri Remote gegen zwei lokale Server: den Demo-Server und einen lokal
/// gebauten Server ab 0.2.0 (etwa "Ferienhaus (Test)" auf 8798). Oben links in der Mediathek "Server" (Name des gezeigten, vor der Suche),
/// darin beide Server mit Ampel; "Wechseln" zeigt die Titel des zweiten, keine des ersten; Menue fuehrt zurueck. Entfernen
/// steht da, wird hier nicht ausgefuehrt (iOS-Test). Tokens nur im Speicher (`-server2`), am Server aendert sich nichts.
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_SERVER2=http://127.0.0.1:8798 \
///       TEST_RUNNER_FILMHORT_SERVER2_TOKEN=<token> xcodebuild test … -only-testing:Cinevia-tvOS-UITests/ServerwahlTests
@MainActor
final class ServerwahlTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_904

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func fokus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let eigene = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return eigene.exists ? eigene.identifier : "(\(e.label))"
    }

    func ansicht() -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/ansicht")!, timeoutInterval: 20)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var daten: Data?
        let fertig = expectation(description: "ansicht")
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 25)
        return daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func kacheln(_ a: [String: Any]) -> Set<String> {
        Set((a["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") })
    }

    /// Mit Tasten bis zum Fokus `ziel`; zaehlt die Schritte (nil = nicht erreicht)
    func gehe(_ app: XCUIApplication, zu ziel: String, mit taste: XCUIRemote.Button, hoechstens: Int = 12) -> Int? {
        for n in 0...hoechstens {
            if fokus(app) == ziel { return n }
            if n == hoechstens { break }
            remote.press(taste)
            Thread.sleep(forTimeInterval: 0.4)
        }
        return nil
    }

    func testWechselnMitFernbedienung() throws {
        guard let demo = env["FILMHORT_DEMO"], let zweiter = env["FILMHORT_SERVER2"], let token2 = env["FILMHORT_SERVER2_TOKEN"] else {
            throw XCTSkip("FILMHORT_DEMO, FILMHORT_SERVER2 und FILMHORT_SERVER2_TOKEN fehlen (zwei lokale Server, nie der Pi)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-server2", zweiter,
                               "-server2-token", token2, "-einrichtung-hinweise", "aus", "-wiederherstellen", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", "t"]
        app.launch()
        let knopf = element(app, "server_wahl_oeffnen")
        XCTAssertTrue(knopf.waitForExistence(timeout: 30), "Server oben in der Mediathek")
        Thread.sleep(forTimeInterval: 2)
        let vorher = kacheln(ansicht())
        XCTAssertFalse(vorher.isEmpty, "Titel des Demo-Servers")
        let nameVorher = knopf.label

        // Nach oben in die Kopfzeile (ueber Weiterschauen und Filterleiste)
        var schritte = 0
        var f = fokus(app)
        var spur = [f]
        let kopf = { (k: String) in k == "server_wahl_oeffnen" || k == "suche" || k == "filter" || (k.hasPrefix("(") && !k.contains(":")) }
        while !kopf(f), schritte < 14 {
            remote.press(.up)
            schritte += 1
            Thread.sleep(forTimeInterval: 0.6)
            f = fokus(app)
            spur.append(f)
        }
        print("SERVERWAHL tvOS hoch: \(spur)")
        // "Server" steht links vor der Suche: nach links, bis der Knopf selbst den Fokus hat
        var links = 0
        while !knopf.hasFocus, links < 4 {
            remote.press(.left)
            links += 1
            Thread.sleep(forTimeInterval: 0.6)
            spur.append(fokus(app))
        }
        guard knopf.hasFocus else {
            return XCTFail("Fokus erreicht Server nicht: \(spur)")
        }
        print("SERVERWAHL tvOS: \(schritte) hoch, \(links) links bis Server")
        remote.press(.select)
        XCTAssertTrue(element(app, "server_hinzufuegen").waitForExistence(timeout: 10), "Bildschirm Server")
        XCTAssertEqual(ansicht()["bildschirm"] as? String, "server_wahl")
        let wahl = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'server_wahl:'"))
        XCTAssertEqual(wahl.count, 2, "zwei gekoppelte Server")
        let wechseln = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'server_umschalten:'")).firstMatch
        XCTAssertTrue(wechseln.exists)
        let ziel = wechseln.identifier
        guard let runter = gehe(app, zu: ziel, mit: .down, hoechstens: 8) else {
            return XCTFail("Fokus erreicht Wechseln nicht, steht auf \(fokus(app))")
        }
        print("SERVERWAHL tvOS: \(runter) runter bis \(ziel)")
        remote.press(.select)

        // Mediathek des zweiten Servers, keine Titel des ersten
        let da = expectation(for: NSPredicate { _, _ in
            let a = self.ansicht()
            let k = self.kacheln(a)
            return a["bildschirm"] as? String == "mediathek" && !k.isEmpty && k.isDisjoint(with: vorher)
        }, evaluatedWith: nil)
        wait(for: [da], timeout: 30)
        XCTAssertTrue(knopf.waitForExistence(timeout: 10))
        let name = knopf.label
        print("SERVERWAHL tvOS nach dem Wechsel: \(name), \(kacheln(ansicht()).sorted())")
        XCTAssertNotEqual(name, nameVorher, "Kopfzeile nennt den neuen Server")
    }
}

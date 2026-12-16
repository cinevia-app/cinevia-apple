import XCTest

/// Profile am Mac gegen den Beispielserver: Karte "Wer schaut?" als Blatt beim Start, Klick auf Kinder wechselt
/// (Mediathek zeigt weniger Titel), Esc schliesst die Karte ohne Wechsel; am Ende wieder Familie.
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test … -scheme Cinevia-macOS -only-testing:Cinevia-macOS-UITests/ProfilMacTests
@MainActor
final class ProfilMacTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_904

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func anfrage(_ basis: String, _ pfad: String, token: String, methode: String = "GET", koerper: String? = nil) throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: basis + "/api/v1" + pfad)!, timeoutInterval: 15)
        r.httpMethod = methode
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let koerper { r.httpBody = Data(koerper.utf8); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        var daten: Data?
        var status = 0
        let fertig = expectation(description: pfad)
        URLSession.shared.dataTask(with: r) { d, a, _ in daten = d; status = (a as? HTTPURLResponse)?.statusCode ?? 0; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 20)
        return (status, daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
    }

    func app(_ pfad: String) throws -> [String: Any] { try anfrage("http://127.0.0.1:\(port)", pfad, token: "t").1 }

    func kacheln() throws -> Int {
        let e = try app("/ansicht")["elemente"] as? [[String: Any]] ?? []
        return e.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") }.count
    }

    func testKarteAmMac() throws {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (werkzeuge/demo-server.sh)") }
        _ = try anfrage(demo, "/ich", token: "demo", methode: "PATCH", koerper: #"{"profil_id":"pro-1"}"#)
        defer { _ = try? anfrage(demo, "/ich", token: "demo", methode: "PATCH", koerper: #"{"profil_id":"pro-1"}"#) }
        let a = XCUIApplication()
        a.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                             "-steuerung-port", String(port), "-steuerung-token", "t", "-profilwahl", "an"]
        a.launch()
        a.activate()
        XCTAssertTrue(element(a, "profil:pro-1").waitForExistence(timeout: 20), "Karte Wer schaut?")
        XCTAssertTrue(element(a, "profil:pro-2").exists)
        // Esc: Karte zu, Familie bleibt
        a.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element(a, "profil:pro-1").waitForNonExistence(timeout: 5), "Esc schliesst die Karte")
        XCTAssertEqual(try app("/profil")["aktiv"] as? String, "pro-1")
        Thread.sleep(forTimeInterval: 2)
        let familie = try kacheln()

        // Wieder oeffnen (Steuerung), Kinder anklicken
        _ = try anfrage("http://127.0.0.1:\(port)", "/profil", token: "t", methode: "PUT", koerper: #"{"karte":true}"#)
        XCTAssertTrue(element(a, "profil:pro-2").waitForExistence(timeout: 5))
        element(a, "profil:pro-2").click()
        XCTAssertTrue(element(a, "profil:pro-2").waitForNonExistence(timeout: 8), "Karte zu nach der Wahl")
        XCTAssertEqual(try app("/profil")["aktiv"] as? String, "pro-2")
        Thread.sleep(forTimeInterval: 3)
        let kinder = try kacheln()
        print("PROFIL Mac: Familie \(familie), Kinder \(kinder)")
        XCTAssertLessThan(kinder, familie)
    }
}

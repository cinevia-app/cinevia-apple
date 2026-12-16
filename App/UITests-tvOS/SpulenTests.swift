import XCTest

/// Spulen mit der Touchflaeche (Siri Remote) auf einem 5-Minuten-Medium mit 5 Kapiteln (build/spulen/lang.mkv):
/// Klick rechts/links +/-10 s, Halten rechts spult beschleunigt (Vorschau); runter oeffnet die Kapitelleiste, darin
/// bewegen die Pfeile den Fokus (laufendes Kapitel zuerst), Klick springt, "hoch" laesst die Leiste offen. Positionen ueber die Steuerung der App (zustand_lesen).
/// Wischen kann XCUIRemote nicht; das prueft Lauf X am Geraet.
///
///     (siehe docs/geraetetest.md, Lauf X: ffmpeg erzeugt build/spulen/lang.mkv)
///     TEST_RUNNER_FILMHORT_SPULMEDIUM=$PWD/build/spulen/lang.mkv xcodebuild test … -only-testing:Cinevia-tvOS-UITests/SpulenTests
@MainActor
final class SpulenTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_896

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func lies(_ pfad: String) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var daten: Data?
        let fertig = expectation(description: pfad)
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 15)
        return try XCTUnwrap(daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, pfad)
    }

    func position() throws -> Double {
        Thread.sleep(forTimeInterval: 1.1) // zustand_lesen ist auf einen Aufruf je Sekunde gedrosselt
        return try XCTUnwrap(lies("/zustand")["position"] as? Double)
    }

    /// Ansicht der App: Details des Elements touchflaeche
    func fokus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let eigene = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return eigene.exists ? eigene.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    func touchflaeche() throws -> String {
        let a = try lies("/ansicht")
        let e = (a["elemente"] as? [[String: Any]])?.first { $0["id"] as? String == "touchflaeche" }
        return "\(e?["text"] ?? "-") \(e?["details"] ?? "")"
    }

    /// Bis die Bedienleiste von selbst verschwindet (dann spult die Touchflaeche)
    func warteOhneLeiste(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "zurueck").waitForNonExistence(timeout: 15), "Bedienleiste blendet aus")
        Thread.sleep(forTimeInterval: 0.5)
    }

    func testKlickHaltenUndKapitel() throws {
        guard let medium = env["FILMHORT_SPULMEDIUM"] else { throw XCTSkip("FILMHORT_SPULMEDIUM fehlt (build/spulen/lang.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-oeffnen", medium, "-steuerung-port", String(port), "-steuerung-token", "t", "-einrichtung-hinweise", "aus"]
        app.launch()
        XCTAssertTrue(element(app, "zurueck").waitForExistence(timeout: 30), "Wiedergabe")
        warteOhneLeiste(app)
        print("SPULEN Touchflaeche: \(try touchflaeche())")

        // Klick rechts: +10 s, Klick links: -10 s
        let p0 = try position()
        remote.press(.right)
        let p1 = try position()
        print("SPULEN Klick rechts: \(p0) -> \(p1), \(try touchflaeche())")
        XCTAssertEqual(p1 - p0, 11, accuracy: 3, "Klick rechts spult 10 s vor")
        XCTAssertFalse(element(app, "zurueck").exists, "Klick holt die Leiste nicht")
        remote.press(.left)
        let p2 = try position()
        print("SPULEN Klick links: \(p1) -> \(p2)")
        XCTAssertEqual(p2 - p1, -9, accuracy: 3, "Klick links spult 10 s zurueck")

        // Halten rechts 3,5 s: 0,5 s bis zum Erkennen, dann 30/s, ab 1,5 s 60/s, ab 3 s 120/s -> gut 100 s
        remote.press(.right, forDuration: 3.5)
        let p3 = try position()
        print("SPULEN Halten rechts: \(p2) -> \(p3), \(try touchflaeche())")
        XCTAssertGreaterThan(p3 - p2, 60, "Halten spult beschleunigt")

        // Kapitelleiste (runter): Fokus auf dem laufenden Kapitel, Pfeil rechts bewegt ihn (spult nicht), Klick springt
        remote.press(.down)
        XCTAssertTrue(element(app, "kapitel:1").waitForExistence(timeout: 5), "Kapitelleiste")
        Thread.sleep(forTimeInterval: 0.6)
        let laufend = Int((p3 / 60).rounded(.down)) + 1
        XCTAssertEqual(fokus(app), "kapitel:\(laufend)", "Fokus auf dem laufenden Kapitel")
        XCTAssertEqual(try touchflaeche().hasPrefix("aus"), true, "mit Kapitelleiste spult die Touchflaeche nicht")
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(fokus(app), "kapitel:\(laufend + 1)", "Pfeil rechts: naechstes Kapitel im Fokus")
        remote.press(.up)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(element(app, "kapitel:1").exists, "hoch: Kapitelleiste bleibt")
        remote.press(.select)
        let p4 = try position()
        print("SPULEN Kapitel gewaehlt: \(p3) -> \(p4) (erwartet ab \(laufend * 60))")
        XCTAssertEqual(p4, Double(laufend * 60) + 1.5, accuracy: 2.5, "Klick springt zum gewaehlten Kapitel")
        XCTAssertTrue(element(app, "kapitel:1").waitForNonExistence(timeout: 3), "Kapitelleiste zu nach der Wahl")
        // Danach hat wieder die Touchflaeche den Fokus: Klick rechts spult
        XCTAssertTrue(element(app, "zurueck").waitForNonExistence(timeout: 15), "ohne Leiste")
        let p5 = try position()
        remote.press(.right)
        let p6 = try position()
        print("SPULEN nach Kapitel Klick rechts: \(p5) -> \(p6)")
        XCTAssertEqual(p6 - p5, 11, accuracy: 3, "Touchflaeche spult wieder")
    }
}

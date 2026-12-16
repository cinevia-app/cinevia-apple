import XCTest

/// Spulen auf dem Bild (iPhone, iPad): Doppeltipp rechts/links +/- Spulschritt mit Anzeige "+10 s", zwei Doppeltipps
/// zaehlen zusammen; Wischen waagrecht spult mit Vorschau (volle Breite 5 Minuten); Doppel- und Dreifachtipp in der
/// Bildmitte spulen nicht (der Dreifachtipp gehoert dem A/B-Vergleich); ein Tipp blendet die Leiste ein und aus. Medium wie bei tvOS (build/spulen/lang.mkv, 5 Minuten). Positionen ueber die Steuerung (zustand_lesen).
///
///     TEST_RUNNER_FILMHORT_SPULMEDIUM=$PWD/build/spulen/lang.mkv xcodebuild test -project Cinevia.xcodeproj \
///       -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/SpulGestenTests
@MainActor
final class SpulGestenTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_895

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

    func touchflaeche() throws -> String {
        let a = try lies("/ansicht")
        let e = (a["elemente"] as? [[String: Any]])?.first { $0["id"] as? String == "touchflaeche" }
        return "\(e?["details"] ?? "-")"
    }

    func testDoppeltippUndWischen() throws {
        guard let medium = env["FILMHORT_SPULMEDIUM"] else { throw XCTSkip("FILMHORT_SPULMEDIUM fehlt (build/spulen/lang.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-oeffnen", medium, "-steuerung-port", String(port), "-steuerung-token", "t", "-einrichtung-hinweise", "aus"]
        app.launch()
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 30), "Wiedergabe")
        // Ohne Leiste, damit kein Knopf unter dem Finger liegt
        XCTAssertTrue(element(app, "abspielen_pause").waitForNonExistence(timeout: 15), "Leiste blendet aus")
        let fenster = app
        let rechts = fenster.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        let links = fenster.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))

        // Doppeltipp rechts: +10 s, Anzeige an der rechten Seite; zweimal: +20 s
        let p0 = try position()
        rechts.doubleTap()
        let anzeige = try lies("/ansicht")["elemente"].map { "\($0)".contains("doppeltipp") } ?? false
        let p1 = try position()
        print("GESTEN Anzeige: \(anzeige), Leiste: \(element(app, "abspielen_pause").exists), \(p0) -> \(p1), Fenster \(fenster.frame), \(try touchflaeche())")
        XCTAssertTrue(anzeige, "Anzeige beim Doppeltipp")
        print("GESTEN Doppeltipp rechts: \(p0) -> \(p1) \(try touchflaeche())")
        XCTAssertEqual(p1 - p0, 11, accuracy: 3, "Doppeltipp rechts +10 s")
        XCTAssertFalse(element(app, "abspielen_pause").exists, "Doppeltipp holt die Leiste nicht")
        rechts.doubleTap()
        Thread.sleep(forTimeInterval: 0.4)
        rechts.doubleTap()
        let elemente = try lies("/ansicht")["elemente"] as? [[String: Any]] ?? []
        let summe = elemente.first { $0["id"] as? String == "doppeltipp" }?["text"] as? String ?? ""
        let p2 = try position()
        print("GESTEN zweimal rechts: \(p1) -> \(p2), Anzeige \(summe)")
        XCTAssertEqual(p2 - p1, 21, accuracy: 3, "zwei Doppeltipps +20 s")
        XCTAssertTrue(summe.contains("20"), "Anzeige zaehlt zusammen: \(summe)")

        // Doppeltipp links: -10 s
        Thread.sleep(forTimeInterval: 1)
        links.doubleTap()
        let p3 = try position()
        print("GESTEN Doppeltipp links: \(p2) -> \(p3)")
        XCTAssertEqual(p3 - p2, -9, accuracy: 3, "Doppeltipp links -10 s")

        // Wischen von 30 % nach 70 % der Breite: +2 Minuten (volle Breite 5 Minuten)
        let von = fenster.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let nach = fenster.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        von.press(forDuration: 0.05, thenDragTo: nach, withVelocity: .slow, thenHoldForDuration: 0.3)
        let p4 = try position()
        print("GESTEN Wischen: \(p3) -> \(p4) \(try touchflaeche())")
        XCTAssertEqual(p4 - p3, 121, accuracy: 15, "Wischen ueber 40 % der Breite: +2 min")
        XCTAssertFalse(element(app, "spul_vorschau").exists, "Vorschau weg nach dem Loslassen")

        // Bildmitte: Doppeltipp und Dreifachtipp (A/B-Vergleich im Testbetrieb) spulen nicht und zeigen keinen Sprung
        let mitte = fenster.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        Thread.sleep(forTimeInterval: 1.5)
        let p5 = try position()
        mitte.doubleTap()
        let ohneSprung = !((try lies("/ansicht")["elemente"] as? [[String: Any]])?.contains { $0["id"] as? String == "doppeltipp" } ?? false)
        XCTAssertTrue(ohneSprung, "Doppeltipp in der Mitte zeigt keinen Sprung")
        mitte.doubleTap()
        mitte.tap()
        let p6 = try position()
        print("GESTEN Mitte Doppel- und Dreifachtipp: \(p5) -> \(p6) \(try touchflaeche())")
        XCTAssertEqual(p6 - p5, 2.2, accuracy: 2.5, "Mitte spult nicht (nur die Zeit laeuft weiter)")
        // Dreifachtipp hat die Leiste nicht geholt; falls doch (Simulator zu langsam): ausblenden lassen
        _ = element(app, "abspielen_pause").waitForNonExistence(timeout: 6)
        Thread.sleep(forTimeInterval: 1)

        // Ein Tipp: Leiste ein, noch einer: aus
        mitte.tap()
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 3), "Tipp holt die Leiste")
        Thread.sleep(forTimeInterval: 0.8)
        mitte.tap()
        XCTAssertTrue(element(app, "abspielen_pause").waitForNonExistence(timeout: 3), "zweiter Tipp blendet sie aus")
    }

    /// iPad mit Tastatur: dieselben Befehle wie am Mac (Menueleiste von iPadOS)
    func testTastaturAmIPad() throws {
        guard let medium = env["FILMHORT_SPULMEDIUM"] else { throw XCTSkip("FILMHORT_SPULMEDIUM fehlt (build/spulen/lang.mkv)") }
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("nur iPad") }
        let app = XCUIApplication()
        app.launchArguments = ["-oeffnen", medium, "-steuerung-port", String(port), "-steuerung-token", "t", "-einrichtung-hinweise", "aus"]
        app.launch()
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 30), "Wiedergabe")
        Thread.sleep(forTimeInterval: 1)
        app.typeKey(" ", modifierFlags: [])
        let z = try lies("/zustand")
        print("GESTEN iPad Leertaste: \(z["status"] ?? "-")")
        XCTAssertEqual(z["status"] as? String, "pausiert", "Leertaste haelt an")
        let p0 = try position()
        app.typeKey(.rightArrow, modifierFlags: [])
        let p1 = try position()
        print("GESTEN iPad rechts: \(p0) -> \(p1)")
        XCTAssertEqual(p1 - p0, 10, accuracy: 1.5, "Pfeil rechts +10 s (pausiert)")
        app.typeKey(.rightArrow, modifierFlags: .shift)
        let p2 = try position()
        print("GESTEN iPad Umschalt rechts: \(p1) -> \(p2)")
        XCTAssertEqual(p2 - p1, 60, accuracy: 1.5, "Umschalt+Pfeil +60 s")
        app.typeKey(.escape, modifierFlags: [])
        let esc = element(app, "abspielen_pause").waitForNonExistence(timeout: 3)
        print("GESTEN iPad Esc: \(esc ? "beendet" : "nichts")")
        if !esc { app.typeKey(".", modifierFlags: .command) }
        XCTAssertTrue(element(app, "abspielen_pause").waitForNonExistence(timeout: 5), "Esc bzw. Cmd-. beendet die Wiedergabe")
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(element(app, "kuerzel_fertig").waitForExistence(timeout: 3), "Wahl-Cmd-K: Tastaturkuerzel")
        element(app, "kuerzel_fertig").tap()
        XCTAssertTrue(element(app, "kuerzel_fertig").waitForNonExistence(timeout: 3))
    }
}

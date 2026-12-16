import XCTest

/// Wiedergabe mit der Tastatur am Mac (Menue Wiedergabe): Leertaste, Pfeile (+/- Spulschritt), Umschalt+Pfeil 60 s (beide mit
/// der Anzeige "+10 s" bzw. "+60 s" wie der Doppeltipp auf iOS), Befehl+Pfeil Kapitel, F Vollbild, Esc verlaesst erst das Vollbild, dann die
/// Wiedergabe; Wahl-Cmd-K (und Hilfe-Menue) zeigt die Tastaturkuerzel. Halten prueft werkzeuge/tasten-halten-pruefen.sh. Positionen ueber die Steuerung der App (zustand_lesen).
///
///     TEST_RUNNER_FILMHORT_SPULMEDIUM=$PWD/build/spulen/lang.mkv xcodebuild test -project Cinevia.xcodeproj \
///       -scheme Cinevia-macOS -destination 'platform=macOS' -only-testing:Cinevia-macOS-UITests/WiedergabeTastenTests
@MainActor
final class WiedergabeTastenTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_898

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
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

    func zustand() throws -> [String: Any] {
        Thread.sleep(forTimeInterval: 1.1) // zustand_lesen ist auf einen Aufruf je Sekunde gedrosselt
        return try lies("/zustand")
    }

    func position() throws -> Double { try XCTUnwrap(zustand()["position"] as? Double) }

    /// Anzeige des Sprungs ("+10 s" an der Seite, 1,2 s lang) gleich nach der Taste: Text und Geste aus ansicht_lesen
    func sprung() throws -> String {
        let e = (try lies("/ansicht")["elemente"] as? [[String: Any]])?.first { $0["id"] as? String == "doppeltipp" }
        return "\(e?["text"] ?? "-") \(e?["details"] ?? "-")"
    }

    func testTastenInDerWiedergabe() throws {
        guard let medium = env["FILMHORT_SPULMEDIUM"] else { throw XCTSkip("FILMHORT_SPULMEDIUM fehlt (build/spulen/lang.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-oeffnen", medium, "-steuerung-port", String(port), "-steuerung-token", "t", "-einrichtung-hinweise", "aus"]
        app.launch()
        app.activate()
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 30), "Wiedergabe")
        Thread.sleep(forTimeInterval: 1)

        // Menue Wiedergabe mit allen Aktionen
        let menue = app.menuBars.menuBarItems["Wiedergabe"].exists ? app.menuBars.menuBarItems["Wiedergabe"] : app.menuBars.menuBarItems["Playback"]
        XCTAssertTrue(menue.exists, "Menue Wiedergabe")
        menue.click()
        let punkte = app.menuBars.menuItems.allElementsBoundByIndex.map(\.title).filter { !$0.isEmpty }
        print("TASTEN Menue: \(punkte)")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertGreaterThanOrEqual(punkte.count, 12, "Menuepunkte: \(punkte)")

        // Leertaste: Pause und weiter
        app.typeKey(" ", modifierFlags: [])
        let z1 = try zustand()
        print("TASTEN Leertaste: \(z1["status"] ?? "-")")
        XCTAssertEqual(z1["status"] as? String, "pausiert", "Leertaste haelt an")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertEqual(try zustand()["status"] as? String, "spielt", "Leertaste spielt weiter")

        // Pfeil rechts/links: +/- 10 s
        let p0 = try position()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertEqual(try sprung(), "+10 s Sprung per taste", "Anzeige des Sprungs wie beim Doppeltipp")
        let p1 = try position()
        print("TASTEN rechts: \(p0) -> \(p1)")
        XCTAssertEqual(p1 - p0, 11, accuracy: 3, "Pfeil rechts +10 s")
        app.typeKey(.leftArrow, modifierFlags: [])
        let p2 = try position()
        print("TASTEN links: \(p1) -> \(p2)")
        XCTAssertEqual(p2 - p1, -9, accuracy: 3, "Pfeil links -10 s")

        // Umschalt+Pfeil: 60 s
        app.typeKey(.rightArrow, modifierFlags: .shift)
        XCTAssertEqual(try sprung(), "+60 s Sprung per taste_umschalt", "Anzeige des Sprungs mit Umschalt")
        let p3 = try position()
        print("TASTEN Umschalt rechts: \(p2) -> \(p3)")
        XCTAssertEqual(p3 - p2, 61, accuracy: 3, "Umschalt+Pfeil rechts +60 s")

        // Halten (beschleunigt) braucht echte Tastenereignisse, die der Testlauf nicht schicken darf:
        // werkzeuge/tasten-halten-pruefen.sh
        let p4 = p3
        // Befehl+Pfeil links: Anfang des laufenden Kapitels (60-s-Raster)
        app.typeKey(.leftArrow, modifierFlags: .command)
        let p5 = try position()
        print("TASTEN Kapitel zurueck: \(p4) -> \(p5)")
        XCTAssertEqual(p5, (p4 / 60).rounded(.down) * 60 + 1.5, accuracy: 3, "Befehl+Pfeil links: Kapitelanfang")

        // F: Vollbild, Esc verlaesst es (Wiedergabe bleibt), Esc beendet die Wiedergabe
        let fenster = app.windows.firstMatch
        let vorher = fenster.frame
        app.typeKey("f", modifierFlags: [])
        Thread.sleep(forTimeInterval: 2)
        print("TASTEN Vollbild: \(vorher) -> \(fenster.frame)")
        XCTAssertGreaterThan(fenster.frame.width, vorher.width, "F: Vollbild")
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(fenster.frame.width, vorher.width, accuracy: 2, "Esc verlaesst das Vollbild")
        XCTAssertTrue(element(app, "abspielen_pause").exists, "Wiedergabe bleibt offen")

        // Cmd-?: Tastaturkuerzel
        // Wahl-Cmd-K: Tastaturkuerzel (Cmd-? gehoert macOS und oeffnet das Hilfe-Menue), dann ueber das Hilfe-Menue
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(element(app, "kuerzel_fertig").waitForExistence(timeout: 3), "Wahl-Cmd-K zeigt die Tastaturkuerzel")
        let zeilen = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'kuerzel:'")).count
        print("TASTEN Uebersicht: \(zeilen) Zeilen")
        XCTAssertGreaterThanOrEqual(zeilen, 12, "Zeilen der Uebersicht")
        element(app, "kuerzel_fertig").click()
        XCTAssertTrue(element(app, "kuerzel_fertig").waitForNonExistence(timeout: 3))
        let hilfe = app.menuBars.menuBarItems["Hilfe"].exists ? app.menuBars.menuBarItems["Hilfe"] : app.menuBars.menuBarItems["Help"]
        hilfe.click()
        let punkt = app.menuBars.menuItems["Tastaturkürzel"].exists ? app.menuBars.menuItems["Tastaturkürzel"] : app.menuBars.menuItems["Keyboard Shortcuts"]
        punkt.click()
        XCTAssertTrue(element(app, "kuerzel_fertig").waitForExistence(timeout: 3), "Hilfe > Tastaturkuerzel")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element(app, "kuerzel_fertig").waitForNonExistence(timeout: 3), "Return schliesst die Uebersicht")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element(app, "abspielen_pause").waitForNonExistence(timeout: 5), "Esc beendet die Wiedergabe")
    }
}

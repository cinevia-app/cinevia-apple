import XCTest

/// Mac mit Tastatur und Maus gegen einen echten Server: Erststart, Seitenleiste, Pfeile/Return/Esc in der Mediathek.
/// Adresse und Token aus der Umgebung des Testlaufs (`TEST_RUNNER_<NAME>`):
///
///     TEST_RUNNER_FILMHORT_SERVER=https://pi:48443 TEST_RUNNER_FILMHORT_PIN=<spki> TEST_RUNNER_FILMHORT_TOKEN=<lesen> \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-macOS -destination 'platform=macOS'
///
/// Die Tastaturauswahl zeigt die Kachel als `isSelected` (Trait der Kachel). Der Erststart schickt eine
/// Kopplungsanfrage an den Server (verfaellt dort nach 5 Minuten), gekoppelt wird nicht.
@MainActor
final class MacTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
    }

    func starte() throws -> XCUIApplication {
        guard let server = env["FILMHORT_SERVER"], let token = env["FILMHORT_TOKEN"] else {
            throw XCTSkip("FILMHORT_SERVER und FILMHORT_TOKEN fehlen (TEST_RUNNER_…)")
        }
        let app = XCUIApplication()
        // -steuerung-port/-token: Steuerung nur im Speicher, sonst fragt der Schluesselbund nach einem Neubau nach
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", token, "-steuerung-port", "47871", "-steuerung-token", "uitest"]
            + (env["FILMHORT_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        app.activate()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Kennung der ausgewaehlten Kachel ("" wenn keine)
    func auswahl(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any)
            .matching(NSPredicate(format: "isSelected == true AND (identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:' OR identifier BEGINSWITH 'weiterschauen:')"))
            .firstMatch
        return e.exists ? e.identifier : ""
    }

    @discardableResult
    func taste(_ app: XCUIApplication, _ k: XCUIKeyboardKey, _ name: String) -> String {
        app.typeKey(k, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.4)
        let a = auswahl(app)
        print("TASTE \(name): \(a)")
        return a
    }

    /// Mediathek: erste Pfeiltaste waehlt die erste Kachel, rechts, runter ins Raster, Return oeffnet, Esc zurueck,
    /// Esc in der Mediathek hebt die Auswahl auf.
    func testTastaturInDerMediathek() throws {
        let app = try starte()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'serie:'")).firstMatch
            .waitForExistence(timeout: 40), "Mediathek mit Serien")
        Thread.sleep(forTimeInterval: 2)
        // Tastaturfokus in die Mediathek: einmal auf eine freie Stelle der Ueberschrift klicken
        // Die Rollflaeche der Mediathek ist die, in der die erste Kachel liegt (die erste ueberhaupt ist die Seitenleiste,
        // Befund 10.11.: Seitenleiste x 45 bis 255, Mediathek 255 bis 1325; Genre-Leiste und Weiterschauen rollen quer)
        let kachel = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'serie:' OR identifier BEGINSWITH 'titel:'")).firstMatch
        let mitte = CGPoint(x: kachel.frame.midX, y: kachel.frame.midY)
        let raster = try XCTUnwrap(app.scrollViews.allElementsBoundByIndex.filter { $0.frame.contains(mitte) }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }, "Rollflaeche der Mediathek")
        print("TASTE Raster \(raster.frame), erste Kachel \(kachel.identifier) \(kachel.frame)")
        raster.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.02)).click()
        let erste = taste(app, .rightArrow, "rechts")
        XCTAssertFalse(erste.isEmpty, "erste Pfeiltaste waehlt eine Kachel")
        let zweite = taste(app, .rightArrow, "rechts")
        XCTAssertNotEqual(zweite, erste, "rechts waehlt die naechste")
        XCTAssertEqual(taste(app, .leftArrow, "links"), erste, "links zurueck")
        let unten = taste(app, .downArrow, "runter")
        XCTAssertNotEqual(unten, erste, "runter waehlt eine andere Kachel")
        XCTAssertEqual(taste(app, .upArrow, "hoch"), erste, "hoch zurueck auf dieselbe Spalte")
        taste(app, .downArrow, "runter")
        // Return oeffnet
        app.typeKey(.return, modifierFlags: [])
        let detail = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'abspielen:' OR identifier BEGINSWITH 'folge:' OR identifier BEGINSWITH 'weiter:'")).firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 15), "Return oeffnet \(unten)")
        print("RETURN oeffnet \(unten): \(detail.identifier)")
        // Esc zurueck
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element(app, unten).waitForExistence(timeout: 5), "Esc zurueck in die Mediathek")
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(detail.exists, "Detailseite zu")
        XCTAssertEqual(auswahl(app), unten, "Auswahl bleibt nach dem Zurueck")
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(auswahl(app), "", "Esc in der Mediathek hebt die Auswahl auf")
    }

    /// Seitenleiste: Serien zeigt nur Serien, Filme keine, "Adresse & Dateien" das Adressfeld, Alle wieder alles.
    func testSeitenleiste() throws {
        let app = try starte()
        XCTAssertTrue(element(app, "serie:ser-4087").waitForExistence(timeout: 40))
        let leiste = app.outlines.firstMatch
        XCTAssertTrue(leiste.exists, "Seitenleiste")
        eintrag(leiste, "leiste:serien").click()
        XCTAssertTrue(element(app, "serie:ser-4087").waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        let filme = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'")).count
        print("SEITENLEISTE Serien: \(filme) Einzeltitel")
        XCTAssertEqual(filme, 0, "Serien ohne Filme")
        eintrag(leiste, "leiste:filme").click()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(element(app, "serie:ser-4087").exists, "Filme ohne Serien")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'")).firstMatch.exists)
        eintrag(leiste, "leiste:auswahl").click()
        XCTAssertTrue(element(app, "adresse").waitForExistence(timeout: 5), "Adressfeld")
        eintrag(leiste, "leiste:alle").click()
        XCTAssertTrue(element(app, "serie:ser-4087").waitForExistence(timeout: 5), "wieder alles")
    }

    /// Eintrag der Seitenleiste ueber seine Kennung (nicht ueber den Text: der haengt an der Sprache)
    private func eintrag(_ leiste: XCUIElement, _ id: String) -> XCUIElement {
        leiste.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Erststart ohne Kopplung: Server finden, Adresse mit der Tastatur, Return verbindet, Codefeld mit Restzeit.
    func testErststartOhneKopplung() throws {
        guard let server = env["FILMHORT_SERVER"] else { throw XCTSkip("FILMHORT_SERVER fehlt") }
        let app = XCUIApplication()
        app.launchArguments = ["-ohne-server", "-steuerung-port", "47872", "-steuerung-token", "uitest"]
        app.launch()
        app.activate()
        let adresse = app.textFields["server_adresse"]
        XCTAssertTrue(adresse.waitForExistence(timeout: 15), "Erststart zeigt Server finden")
        XCTAssertTrue(eintrag(app.outlines.firstMatch, "leiste:auswahl").exists, "Seitenleiste")
        adresse.click()
        adresse.typeText(server + "\r")
        let code = app.textFields["code"]
        XCTAssertTrue(code.waitForExistence(timeout: 20), "Codefeld nach dem Verbinden")
        let rest = app.staticTexts["code_rest"]
        XCTAssertTrue(rest.waitForExistence(timeout: 3), "Restzeit")
        print("ERSTSTART Mac: Codefeld, \(rest.label.isEmpty ? (rest.value as? String ?? "") : rest.label)")
    }
}

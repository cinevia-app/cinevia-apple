import XCTest

/// Metadaten, Filterleiste und Altersfreigabe mit Touch gegen den Demo-Server (werkzeuge/demo-server.sh, erfundene
/// Metadaten in werkzeuge/demo/katalog.json):
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS \
///       -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/MetadatenTests
///
/// Nur Kennungen, laeuft auch mit `-testLanguage en`. Aendert am Server nichts; die PIN der Altersfreigabe kommt als
/// Startargument (`-altersfreigabe-pin`, nur im Speicher), der Schluesselbund bleibt unberuehrt.
@MainActor
final class MetadatenTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func starte(_ extra: [String] = []) throws -> XCUIApplication {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo"] + extra
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func rolleZu(_ app: XCUIApplication, _ id: String, max: Int = 15) -> XCUIElement {
        let e = element(app, id)
        var n = 0
        while !(e.exists && e.isHittable), n < max {
            app.swipeUp(velocity: .slow)
            n += 1
        }
        // Halb unter dem Fensterrand zaehlt die Kachel als hittable, ein Tippen auf ihre Mitte trifft aber nichts
        // (Genre-Leiste und Weiterschauen schieben das Raster nach unten): kurz nachziehen, bis sie ganz drin ist
        let unten = app.windows.firstMatch.frame.maxY - 40
        for _ in 0..<4 where e.exists && e.frame.maxY > unten {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
            Thread.sleep(forTimeInterval: 0.5)
        }
        return e
    }

    /// Kennungen aller Kacheln, die beim Rollen bis ans Ende erscheinen (das Raster erzeugt sie erst beim Rollen)
    func kennungen(_ app: XCUIApplication) -> Set<String> {
        var s = Set<String>()
        let p = NSPredicate(format: "identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:' OR identifier BEGINSWITH 'weiterschauen:'")
        for _ in 0..<8 {
            for e in app.descendants(matching: .any).matching(p).allElementsBoundByIndex { s.insert(e.identifier) }
            app.swipeUp(velocity: .slow)
        }
        return s
    }

    /// Genre-Knopf in der waagrechten Leiste: nach links wischen, bis er sichtbar ist
    func genre(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let e = element(app, "genre:\(id)")
        let anker = element(app, "genre:alle")
        var n = 0
        while !(e.exists && e.isHittable), n < 8, anker.exists {
            anker.swipeLeft(velocity: .slow)
            n += 1
        }
        return e
    }

    func testDetailseiteMitMetadaten() throws {
        let app = try starte()
        let kachel = rolleZu(app, "titel:tit-2002")
        XCTAssertTrue(kachel.waitForExistence(timeout: 30), "Nordlicht in der Mediathek")
        kachel.tap()
        XCTAssertTrue(element(app, "meta:fsk").waitForExistence(timeout: 15), "FSK-Plakette")
        XCTAssertTrue(element(app, "meta:fsk").label.contains("12"), "FSK 12 im VoiceOver-Label: \(element(app, "meta:fsk").label)")
        // Neue Detailseite (Engine 51): Genres in meta:kopf, Beschreibung nur ohne Handlung
        for id in ["meta:kopf", "meta:originaltitel", "meta:inhalt", "meta:regie", "meta:besetzung"] {
            XCTAssertTrue(element(app, id).exists, "\(id) auf der Detailseite")
        }
        print("METADATEN Detailseite tit-2002: alle Felder da")
    }

    func testFolgentexteInDerSerie() throws {
        let app = try starte()
        let serie = rolleZu(app, "serie:ser-n-hafenamt-lindholm")
        XCTAssertTrue(serie.waitForExistence(timeout: 30), "Hafenamt in der Mediathek")
        serie.tap()
        XCTAssertTrue(element(app, "folgentext:tit-2101").waitForExistence(timeout: 15), "Beschreibung der Folge S01E01")
        element(app, "folge:tit-2101").tap()
        XCTAssertTrue(element(app, "meta:folge").waitForExistence(timeout: 15), "Folge mit Folgentitel im Kopf")
        XCTAssertTrue(element(app, "meta:fsk").exists, "FSK der Serie an der Folge")
    }

    func testGenreFilterUndSortierung() throws {
        let app = try starte()
        XCTAssertTrue(element(app, "genre:alle").waitForExistence(timeout: 30), "Filterleiste (Server mit Metadaten)")
        let krimi = genre(app, "krimi")
        XCTAssertTrue(krimi.exists, "Genre Krimi")
        krimi.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(rolleZu(app, "titel:tit-2005", max: 6).waitForExistence(timeout: 10), "Krimi: Die letzte Faehre")
        XCTAssertFalse(element(app, "titel:tit-2001").exists, "Krimi: keine Uhrmacherin")
        XCTAssertTrue(krimi.isSelected, "gewaehltes Genre als ausgewaehlt gemeldet")
        krimi.tap()
        XCTAssertTrue(element(app, "titel:tit-2001").waitForExistence(timeout: 10), "zweites Antippen hebt den Filter auf")
        XCTAssertTrue(element(app, "sortierung").exists && element(app, "jahre").exists, "Sortierung und Jahre in der Leiste")
    }

    func testAltersfreigabe() throws {
        let app = try starte(["-app.altersfreigabe", "12", "-altersfreigabe-pin", "4711"])
        XCTAssertTrue(element(app, "genre:alle").waitForExistence(timeout: 30), "Mediathek geladen")
        Thread.sleep(forTimeInterval: 2)
        let gesehen = kennungen(app)
        print("ALTERSFREIGABE gesehen: \(gesehen.sorted())")
        XCTAssertTrue(gesehen.contains("titel:tit-2002"), "FSK 12 sichtbar")
        for id in ["titel:tit-2004", "titel:tit-2005", "titel:tit-2009", "weiterschauen:tit-2004"] {
            XCTAssertFalse(gesehen.contains(id), "\(id) ausgeblendet")
        }
        for _ in 0..<8 { app.swipeDown() }
        // Einstellungen: PIN falsch, dann richtig, Grenze sichtbar
        while app.navigationBars.buttons.element(boundBy: 0).exists, !element(app, "einstellungen").isHittable {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        guard element(app, "einstellungen").exists else { throw XCTSkip("Einstellungen nicht erreichbar") }
        element(app, "einstellungen").tap()
        let aendern = rolleZu(app, "altersfreigabe_aendern")
        XCTAssertTrue(aendern.waitForExistence(timeout: 5), "Altersfreigabe in den Einstellungen")
        aendern.tap()
        let pin = element(app, "freigabe_pin")
        if !pin.waitForExistence(timeout: 5) { print("HIERARCHIE\n" + app.debugDescription) }
        XCTAssertTrue(pin.exists, "PIN-Abfrage")
        pin.tap(); pin.typeText("0000")
        element(app, "freigabe_weiter").tap()
        XCTAssertTrue(element(app, "freigabe_meldung").waitForExistence(timeout: 3), "falsche PIN gemeldet")
        XCTAssertFalse(element(app, "freigabe_stufe").exists, "ohne richtige PIN keine Auswahl")
        pin.tap(); pin.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "4711")
        element(app, "freigabe_weiter").tap()
        XCTAssertTrue(element(app, "freigabe_stufe").waitForExistence(timeout: 5), "Auswahl nach der richtigen PIN")
        print("ALTERSFREIGABE ausgeblendet und PIN-Abfrage ok")
    }
}

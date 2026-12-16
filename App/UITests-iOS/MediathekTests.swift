import XCTest

/// iPhone und iPad mit Touch gegen einen echten Server: Erststart, Serienansicht, Zuordnung bestaetigen.
/// Adresse und Tokens aus der Umgebung des Testlaufs (`TEST_RUNNER_<NAME>`):
///
///     TEST_RUNNER_FILMHORT_SERVER=https://pi:48443 TEST_RUNNER_FILMHORT_PIN=<spki> \
///     TEST_RUNNER_FILMHORT_TOKEN=<lesen> TEST_RUNNER_FILMHORT_PFLEGE_TOKEN=<pflegen> \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=…'
///
/// Bestaetigt wird hoechstens ein Titel und nur gegen den Demo-Server (`FILMHORT_DEMO` gleich `FILMHORT_SERVER`) oder
/// ausdruecklich mit `FILMHORT_BESTAETIGEN=<titel>`; sonst nur ansehen.
@MainActor
final class MediathekTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func starte(token: String?, rechte: String? = nil) throws -> XCUIApplication {
        guard let server = env["FILMHORT_SERVER"], let token else { throw XCTSkip("FILMHORT_SERVER bzw. Token fehlen") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", token] + (env["FILMHORT_PIN"].map { ["-server-pin", $0] } ?? [])
            + (rechte.map { ["-server-rechte", $0] } ?? [])
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Bis das Element sichtbar ist rollen (Listen und Raster erzeugen Zeilen erst beim Rollen)
    func rolleZu(_ app: XCUIApplication, _ id: String, max: Int = 25) -> XCUIElement {
        let e = element(app, id)
        var n = 0
        while !(e.exists && e.isHittable), n < max {
            app.swipeUp(velocity: .slow)
            n += 1
        }
        return e
    }

    var istIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    func testErststartOhneKopplung() throws {
        guard let server = env["FILMHORT_SERVER"] else { throw XCTSkip("FILMHORT_SERVER fehlt") }
        let app = XCUIApplication()
        // Ohne Wiederherstellung: eine unterbrochene Wiedergabe eines frueheren Tests (zustand.json) legte nach dem
        // Verbinden die Karte "Weiterschauen bei 0:05?" ueber das Codefeld (Engine 45, docs/offen.md 1w (5))
        app.launchArguments = ["-ohne-server", "-wiederherstellen", "aus"]
        app.launch()
        let adresse = app.textFields["server_adresse"]
        XCTAssertTrue(adresse.waitForExistence(timeout: 15), "Erststart zeigt Server finden")
        if istIPad { XCTAssertTrue(element(app, "leiste:auswahl").exists, "Seitenleiste auf dem iPad") }
        adresse.tap()
        adresse.typeText(server + "\n")
        let code = app.textFields["code"]
        XCTAssertTrue(code.waitForExistence(timeout: 20), "Codefeld nach dem Verbinden")
        XCTAssertTrue(app.staticTexts["code_rest"].waitForExistence(timeout: 3), "Restzeit")
        // In der vollen Suite stehen ueber dem Formular mehr Zeilen (bekannte Server), das Feld liegt dann unter der
        // Tastatur: Tippen traf ins Leere (Hit-Point -1,-1) und die Ziffern kamen nicht an
        for _ in 0..<5 where !code.isHittable { app.swipeUp() }
        XCTAssertTrue(code.isHittable, "Codefeld erreichbar")
        code.tap()
        code.typeText("12")
        // Die Kaestchen folgen dem Feld einen Moment spaeter (in der vollen Suite einmal noch "leer")
        let pin = element(app, "pin")
        for _ in 0..<15 where pin.value as? String != "1 2" { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(pin.value as? String, "1 2", "Kaestchen zeigen die Ziffern")
        print("ERSTSTART Codefeld und Restzeit da (\(istIPad ? "iPad" : "iPhone"))")
    }

    /// Element ganz ins Fenster holen: halb unter dem Rand zaehlt es als hittable, ein Tippen auf seine Mitte trifft aber
    /// nichts (Befund 10.11.: die Genre-Leiste schiebt die erste Kachelreihe bis y 655 bis 915, Fenster 874 hoch)
    func ganzSichtbar(_ app: XCUIApplication, _ e: XCUIElement) {
        let fenster = app.windows.firstMatch.frame
        for _ in 0..<5 where e.exists && e.frame.maxY > fenster.maxY - 40 {
            let von = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            von.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// Erste Serie der Mediathek oeffnen (Pi: Akte X, Demo-Server: Die Sternwarte von Oedmark): Folgen nach Staffeln,
    /// keine Folge der Serie einzeln in der Mediathek, Tippen auf die erste Folge oeffnet ihre Detailseite.
    func testSerienansicht() throws {
        let app = try starte(token: env["FILMHORT_TOKEN"])
        let serie = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'serie:'")).firstMatch
        XCTAssertTrue(serie.waitForExistence(timeout: 30), "Serie als ein Eintrag")
        let serieID = serie.identifier
        if istIPad {
            element(app, "leiste:serien").tap()
            XCTAssertTrue(element(app, serieID).waitForExistence(timeout: 5), "Filter Serien")
            XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'")).firstMatch.exists,
                           "Filter Serien ohne Filme")
        }
        let einzeln = Set(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'"))
            .allElementsBoundByIndex.map(\.identifier))
        let kachel = element(app, serieID)
        ganzSichtbar(app, kachel)
        print("SERIE \(serieID) Rahmen \(kachel.frame), Fenster \(app.windows.firstMatch.frame)")
        kachel.tap()
        // Folgen laedt die Serienansicht erst nach dem Oeffnen (GET /serien/{id}/folgen; am Pi 200 Folgen Akte X)
        let erste = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'folge:'")).firstMatch
        XCTAssertTrue(erste.waitForExistence(timeout: 30), "Folgen in der Serienansicht")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'staffel:'")).firstMatch.exists,
                      "Staffel als Abschnitt")
        let folge = String(erste.identifier.dropFirst("folge:".count))
        XCTAssertFalse(einzeln.contains("titel:\(folge)"), "Folge \(folge) nicht einzeln in der Mediathek")
        let folgen = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'folge:'")).count
        print("SERIE \(serieID): \(folgen) Folgen sichtbar, erste \(folge)")
        ganzSichtbar(app, erste)
        erste.tap()
        // Detailseite: Fassungen zum Abspielen oder (DVD ohne MPEG-2, am Pi Akte X) die Karte "Umwandeln lassen";
        // die Karte bleibt unberuehrt (gegen den Pi keinen Auftrag anlegen)
        let seite = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'abspielen:' OR identifier == 'umwandeln'"))
            .firstMatch
        XCTAssertTrue(seite.waitForExistence(timeout: 15), "Detailseite der Folge")
        XCTAssertTrue(element(app, "meta:folge").exists, "Folge im Kopf der Detailseite")
        print("SERIE Detailseite \(folge): \(seite.identifier)")
    }

    /// Einstellung Startseite (app.startseite, hier als Startargument der UserDefaults): die Mediathek beginnt mit Serien.
    func testStartseiteSerien() throws {
        guard let server = env["FILMHORT_SERVER"], let token = env["FILMHORT_TOKEN"] else { throw XCTSkip("FILMHORT_SERVER bzw. Token fehlen") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", token, "-app.startseite", "serien"]
            + (env["FILMHORT_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'serie:'")).firstMatch
            .waitForExistence(timeout: 30), "Serien")
        Thread.sleep(forTimeInterval: 1)
        let filme = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'")).count
        print("STARTSEITE serien: \(filme) Einzeltitel")
        XCTAssertEqual(filme, 0, "Startseite Serien zeigt keine Filme")
    }

    /// Zuordnung in der Detailseite: erster Film mit Status vorschlag vom Server (`ServerDaten`, Pi: tit-7, Demo-Server:
    /// tit-2006), suchen, Status und Kandidat ansehen. Bestaetigt wird nur gegen den Demo-Server (FILMHORT_DEMO gleich
    /// FILMHORT_SERVER) oder den Titel aus FILMHORT_BESTAETIGEN; gegen den Pi nur lesen.
    func testZuordnungBestaetigen() throws {
        guard let d = ServerDaten.ausUmgebung else { throw XCTSkip("FILMHORT_SERVER bzw. Token fehlen") }
        let demo = ServerDaten.gegenDemo
        let pflege = env["FILMHORT_PFLEGE_TOKEN"] ?? (demo ? env["FILMHORT_TOKEN"] : nil)
        let film: (id: String, titel: String)
        if let b = env["FILMHORT_BESTAETIGEN"], let t = d.json("/titel/\(b)")?["identitaet"] as? [String: Any], let n = t["titel"] as? String {
            film = (b, n)
        } else if let f = d.film(status: "vorschlag") {
            film = f
        } else {
            throw XCTSkip("Server ohne Film mit Status vorschlag")
        }
        let id = film.id
        let app = try starte(token: pflege, rechte: "lesen,abspielen,steuern,pflegen")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'serie:' OR identifier BEGINSWITH 'titel:'"))
            .firstMatch.waitForExistence(timeout: 30), "Mediathek")
        let suche = app.searchFields.firstMatch
        if !suche.exists { app.swipeDown() }
        XCTAssertTrue(suche.waitForExistence(timeout: 5), "Suchfeld")
        suche.tap()
        suche.typeText(film.titel)
        let kachel = element(app, "titel:\(id)")
        XCTAssertTrue(kachel.waitForExistence(timeout: 10), "Treffer \(id) (\(film.titel))")
        kachel.tap()
        let status = rolleZu(app, "zuordnung_bestaetigen")
        // Kennung "zuordnung_status:<status des Servers>", der Text haengt an der Sprache
        let text = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'zuordnung_status:'")).firstMatch
        if !status.exists {
            // schon bestaetigt (frueherer Lauf): dann nur die Anzeige pruefen
            XCTAssertTrue(text.exists && text.identifier == "zuordnung_status:bestaetigt", "Status: \(text.exists ? text.identifier : "-")")
            print("ZUORDNUNG \(id) war schon bestaetigt: \(text.label)")
            return
        }
        XCTAssertTrue(element(app, "kandidat:0").exists, "Kandidat aus /pruefen")
        print("ZUORDNUNG vorher: \(text.exists ? text.label : "-")")
        guard demo || env["FILMHORT_BESTAETIGEN"] == id else {
            print("ZUORDNUNG nicht bestaetigt (nicht der Demo-Server, FILMHORT_BESTAETIGEN nicht gesetzt)")
            return
        }
        status.tap()
        let neu = app.staticTexts["zuordnung_status:bestaetigt"]
        XCTAssertTrue(neu.waitForExistence(timeout: 15), "Status nach dem Bestaetigen: \(text.label)")
        XCTAssertFalse(element(app, "zuordnung_bestaetigen").exists, "Knopf weg")
        print("ZUORDNUNG nachher: \(neu.label)")
    }
}

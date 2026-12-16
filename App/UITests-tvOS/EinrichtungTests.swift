import XCTest

/// Einrichtungshinweis "Bildrate und HDR anpassen" im tvOS-Simulator (dort ist "Inhalt anpassen" immer aus):
/// Karte beim Start mit Fokus auf "Einstellungen oeffnen", wohin der Knopf fuehrt (Einstellungs-App, ausgelesen ueber
/// die Bedienungshilfen), Rueckkehr (Karte bleibt, weil weiter aus), Spaeter, Karte vor der ersten Wiedergabe, Plakette
/// und "Warum 60 Hz?" in der Bedienleiste, Zustand in den Einstellungen.
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/EinrichtungTests
@MainActor
final class EinrichtungTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func starte(_ extra: [String] = []) throws -> XCUIApplication {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "start", "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo",
                               "-einrichtung-hinweise", "an", "-app.hinweise_aus", ""] + extra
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

    func testKarteBeimStartUndEinstellungen() throws {
        let app = try starte()
        XCTAssertTrue(element(app, "hinweis:inhalt_anpassen").waitForExistence(timeout: 30), "Karte beim Start")
        for id in ["hinweis_schritt:1", "hinweis_schritt:2", "hinweis_schritt:3", "hinweis_schritt:4", "hinweis_bild", "hinweis_spaeter"] {
            XCTAssertTrue(element(app, id).exists, id)
        }
        print("KARTE Schritte: " + (1...4).map { element(app, "hinweis_schritt:\($0)").label }.joined(separator: " | "))
        print("KARTE Bild: \(element(app, "hinweis_bild").label)")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(fokus(app), "hinweis_einstellungen", "Fokus auf Einstellungen oeffnen")
        // Barrierefreiheit der Karte (Befunde als AUDIT-Zeilen, siehe docs/barrierefreiheit.md)
        var befunde: [String] = []
        try app.performAccessibilityAudit { issue in
            let z = "\(issue.auditType.rawValue) | \(issue.element?.identifier ?? "-") | \(issue.element?.label ?? "") | \(issue.compactDescription)"
            print("AUDIT einrichtung | \(z)")
            befunde.append(z)
            return true
        }
        print("AUDIT einrichtung: \(befunde.count) Befunde")

        // Einstellungen oeffnen: wohin fuehrt openSettingsURLString?
        druecke(app, .select)
        let einstellungen = XCUIApplication(bundleIdentifier: "com.apple.TVSettings")
        let vorn = einstellungen.wait(for: .runningForeground, timeout: 15)
        print("EINSTELLUNGEN vorn: \(vorn)")
        if vorn {
            Thread.sleep(forTimeInterval: 2)
            let zellen = einstellungen.cells.allElementsBoundByIndex.prefix(30).map { "\($0.identifier)=\($0.label)" }
            print("EINSTELLUNGEN Zellen: " + zellen.joined(separator: " | "))
            let texte = einstellungen.staticTexts.allElementsBoundByIndex.prefix(30).map(\.label)
            print("EINSTELLUNGEN Texte: " + texte.joined(separator: " | "))
            let navi = einstellungen.navigationBars.allElementsBoundByIndex.map(\.identifier)
            print("EINSTELLUNGEN Navigationsleisten: \(navi)")
        }
        XCTAssertTrue(vorn, "Einstellungs-App vorn")

        // Zurueck in die App: weiter aus, also bleibt die Karte
        app.activate()
        XCTAssertTrue(element(app, "hinweis:inhalt_anpassen").waitForExistence(timeout: 10), "Karte nach der Rueckkehr (weiter aus)")
        XCTAssertFalse(element(app, "hinweis_erledigt").exists, "kein Erledigt, solange aus")

        // Spaeter (zweiter Knopf)
        XCTAssertEqual(druecke(app, .down), "hinweis_spaeter")
        druecke(app, .select)
        XCTAssertTrue(element(app, "hinweis:inhalt_anpassen").waitForNonExistence(timeout: 5), "Karte zu nach Spaeter")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'")).firstMatch
            .waitForExistence(timeout: 20), "Mediathek")

        // Einstellungen der App: Zustand rot, Anleitung, Nicht mehr fragen
        // Einstellungen liegen in der Auswahl unter der Mediathek: Menue-Taste zurueck
        // tvOS verliert die Kennung an Knoepfen der Werkzeugleiste; dort zaehlt die Beschriftung
        let istEinstellungen = { (k: String) in k == "einstellungen" || k == "(9 Einstellungen)" || k == "(9 Settings)" }
        // Engine 51: Einstellungen sind der letzte Reiter; Menue fuehrt in die Reiterleiste, dort nach rechts
        var f = druecke(app, .menu)
        for _ in 0..<12 where !istEinstellungen(f) { f = druecke(app, f.hasPrefix("(9 ") ? .right : .up) }
        XCTAssertTrue(istEinstellungen(f), "Einstellungen: \(f)")
        druecke(app, .select)
        let zustand = element(app, "einrichtung:inhalt_anpassen")
        XCTAssertTrue(zustand.waitForExistence(timeout: 10), "Zustand in den Einstellungen")
        print("EINSTELLUNGEN Zustand: \(zustand.label)")
        XCTAssertTrue(element(app, "einrichtung_zeigen:inhalt_anpassen").exists, "Anleitung zeigen")
        XCTAssertTrue(element(app, "einrichtung_aus:inhalt_anpassen").exists, "Nicht mehr fragen")
        // Anleitung zeigen: dieselbe Karte ueber den Einstellungen
        for _ in 0..<12 where f != "einrichtung_zeigen:inhalt_anpassen" { f = druecke(app, .down) }
        XCTAssertEqual(f, "einrichtung_zeigen:inhalt_anpassen")
        druecke(app, .select)
        XCTAssertTrue(element(app, "hinweis:inhalt_anpassen").waitForExistence(timeout: 10), "Karte aus den Einstellungen")
        druecke(app, .menu)
        XCTAssertTrue(element(app, "hinweis:inhalt_anpassen").waitForNonExistence(timeout: 5), "Menue-Taste wie Spaeter")
        XCTAssertTrue(zustand.exists, "zurueck in den Einstellungen")
    }

    func testKarteVorDerErstenWiedergabeUndBedienleiste() throws {
        let app = try starte()
        XCTAssertTrue(element(app, "hinweis_spaeter").waitForExistence(timeout: 30), "Karte beim Start")
        Thread.sleep(forTimeInterval: 1)
        druecke(app, .down)
        druecke(app, .select)
        XCTAssertTrue(element(app, "weiterschauen:tit-2002").waitForExistence(timeout: 20), "Mediathek")
        Thread.sleep(forTimeInterval: 1)
        var f = fokus(app)
        print("FOKUS nach der Karte: \(f)")
        // Engine 51: Startseite, Fokus auf Abspielen im Kopf (nicht in der Reiterleiste), Weiterschauen darunter
        XCTAssertTrue(f == "start_abspielen" || f.hasPrefix("weiterschauen:"), "Fokus nach Spaeter wieder auf der Startseite: \(f)")
        // Reihenfolge von Weiterschauen haengt von frueheren Laeufen ab: in der Reihe erst nach rechts, dann zurueck
        var nachRechts = true
        for _ in 0..<8 where f != "weiterschauen:tit-2002" {
            guard f.hasPrefix("weiterschauen:") else { f = druecke(app, .down); continue }
            let vorher = f
            f = druecke(app, nachRechts ? .right : .left)
            if f == vorher { nachRechts.toggle() }
        }
        XCTAssertEqual(f, "weiterschauen:tit-2002")
        druecke(app, .select)
        let knopf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'weiter:' OR identifier BEGINSWITH 'abspielen:'")).firstMatch
        XCTAssertTrue(knopf.waitForExistence(timeout: 15), "Detailseite")
        Thread.sleep(forTimeInterval: 1)
        druecke(app, .select)
        XCTAssertTrue(element(app, "hinweis:inhalt_anpassen").waitForExistence(timeout: 10), "Karte vor der ersten Wiedergabe (trotz Spaeter beim Start)")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(fokus(app), "hinweis_einstellungen")
        druecke(app, .down)
        druecke(app, .select)
        // Wiedergabe beginnt; Bedienleiste mit Plakette und "Warum 60 Hz?"
        XCTAssertTrue(element(app, "anzeige_anpassung").waitForExistence(timeout: 20), "Plakette in der Bedienleiste")
        XCTAssertTrue(element(app, "warum_60hz").exists, "Warum 60 Hz? in der Bedienleiste")
        print("PLAKETTE \(element(app, "anzeige_anpassung").label)")
    }
}

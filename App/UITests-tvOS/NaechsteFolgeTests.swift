import XCTest

/// Automatisch weiter zur naechsten Folge gegen den Demo-Server (Testmedien von 10 s): Hafenamt Lindholm S01E01 endet,
/// Karte "Naechste Folge in … s" mit Fokus auf "Jetzt abspielen", nach 10 s startet S01E02 von selbst (deren Ende zeigt
/// die Karte fuer S01E03), Pfeile hoch/runter bleiben auf der Karte, Pfeil rechts und Klick auf "Abbrechen" bricht ab
/// (Wiedergabe bleibt offen, Fokus in der Leiste, Pfeil bewegt ihn dort). Nach der letzten Folge der Staffel und mit der
/// Einstellung aus erscheint keine Karte. Alles mit der Fernbedienung (XCUIRemote), nicht ueber die Steuerung.
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/NaechsteFolgeTests
@MainActor
final class NaechsteFolgeTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func starte(_ titel: String, _ extra: [String] = []) throws -> XCUIApplication {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-einrichtung-hinweise", "aus",
                               "-titel", titel, "-ab", "0", "-steuerung-port", "47894", "-steuerung-token", "t"] + extra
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

    /// naechste_folge_lesen ueber die Steuerung der App
    func naechsteFolge() throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:47894/api/v1/wiedergabe/naechste-folge")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var daten: Data?
        let fertig = expectation(description: "naechste-folge")
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 15)
        return try XCTUnwrap(daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
    }

    /// Texte der Karte aus einem Schnappschuss: Die Restzeit zaehlt jede Sekunde herunter; einzeln abgefragte Elemente
    /// (`allElementsBoundByIndex`) konnten zwischen Zaehlen und Lesen verschwinden ("No matches found for Element at
    /// index 4", tvOS-UI-Suite Engine 28).
    static func texte(_ e: XCUIElement) -> [String] {
        guard let s = try? e.snapshot() else { return [] }
        var r: [String] = []
        func gehe(_ n: XCUIElementSnapshot) {
            if n.elementType == .staticText { r.append(n.label) }
            n.children.forEach(gehe)
        }
        gehe(s)
        return r
    }

    func testKarteUndSelbststart() throws {
        let app = try starte("tit-2101")
        let karte = element(app, "naechste_folge")
        XCTAssertTrue(karte.waitForExistence(timeout: 40), "Karte am Ende von S01E01")
        let texte = Self.texte(karte)
        print("NAECHSTE_FOLGE Karte 1: \(texte)")
        XCTAssertTrue(texte.contains { $0.contains("S01E02") }, "Name der naechsten Folge: \(texte)")
        XCTAssertTrue(texte.contains { $0.hasPrefix("Nächste Folge in") || $0.hasPrefix("Next episode in") }, "Restzeit: \(texte)")
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(fokus(app), "naechste_folge_jetzt", "Fokus auf Jetzt abspielen")
        // Nichts druecken: nach 10 s startet S01E02 von selbst; an deren Ende kommt die Karte fuer S01E03
        XCTAssertTrue(karte.waitForNonExistence(timeout: 15), "Karte weg nach dem Selbststart")
        XCTAssertTrue(karte.waitForExistence(timeout: 40), "Karte am Ende von S01E02")
        let zwei = Self.texte(karte)
        print("NAECHSTE_FOLGE Karte 2: \(zwei)")
        XCTAssertTrue(zwei.contains { $0.contains("S01E03") }, "S01E02 lief, jetzt S01E03: \(zwei)")
        // Abbrechen: Pfeil rechts von "Jetzt abspielen" auf "Abbrechen", Klick
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(fokus(app), "naechste_folge_jetzt", "Fokus auf Jetzt abspielen")
        // Die Karte ist die einzige Fokus-Ebene: hoch und runter fuehren nicht aus ihr heraus (offen.md 0j)
        remote.press(.down)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(fokus(app), "naechste_folge_jetzt", "Pfeil runter bleibt auf der Karte")
        remote.press(.up)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(fokus(app), "naechste_folge_jetzt", "Pfeil hoch bleibt auf der Karte")
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(fokus(app), "naechste_folge_abbrechen", "Pfeil rechts: Abbrechen")
        remote.press(.left)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(fokus(app), "naechste_folge_jetzt", "Pfeil links: wieder Jetzt abspielen")
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        remote.press(.select)
        XCTAssertTrue(karte.waitForNonExistence(timeout: 5), "Abbrechen schliesst die Karte")
        let n = try naechsteFolge()
        print("NAECHSTE_FOLGE nach Abbrechen: \(n)")
        XCTAssertEqual(n["abgebrochen"] as? Bool, true, "Knopf Abbrechen")
        // Danach steht die Leiste (Ende) mit Fokus auf einem Knopf, Pfeile bewegen ihn
        XCTAssertTrue(element(app, "zurueck").waitForExistence(timeout: 3), "Leiste am Ende")
        Thread.sleep(forTimeInterval: 0.6)
        let f1 = fokus(app)
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        let f2 = fokus(app)
        print("NAECHSTE_FOLGE Leiste am Ende: \(f1) -> \(f2)")
        XCTAssertFalse(f1.isEmpty, "Fokus in der Leiste")
        XCTAssertNotEqual(f1, f2, "Pfeil bewegt den Fokus in der Leiste")
        Thread.sleep(forTimeInterval: 11)
        XCTAssertFalse(karte.exists, "nach Abbrechen startet nichts")
    }

    /// Menue-Taste bei offener Karte: Abbrechen wie bei Apple, die Wiedergabe bleibt offen
    func testMenueBrichtAb() throws {
        let app = try starte("tit-2101")
        let karte = element(app, "naechste_folge")
        XCTAssertTrue(karte.waitForExistence(timeout: 40), "Karte am Ende von S01E01")
        Thread.sleep(forTimeInterval: 1.2)
        remote.press(.menu)
        XCTAssertTrue(karte.waitForNonExistence(timeout: 5), "Menue schliesst die Karte")
        XCTAssertEqual(try naechsteFolge()["abgebrochen"] as? Bool, true, "Menue-Taste bricht ab")
        XCTAssertTrue(element(app, "zurueck").exists, "Wiedergabe bleibt offen")
    }

    func testLetzteDerStaffelUndEinstellungAus() throws {
        let app = try starte("tit-2103")
        XCTAssertTrue(element(app, "zurueck").waitForExistence(timeout: 30), "Wiedergabe")
        Thread.sleep(forTimeInterval: 16)
        XCTAssertFalse(element(app, "naechste_folge").exists, "S01E03 ist die letzte der Staffel: keine Karte")
        app.terminate()
        let aus = try starte("tit-2101", ["-app.naechste_folge", "NO"])
        XCTAssertTrue(element(aus, "zurueck").waitForExistence(timeout: 30), "Wiedergabe")
        Thread.sleep(forTimeInterval: 16)
        XCTAssertFalse(element(aus, "naechste_folge").exists, "Einstellung aus: keine Karte")
    }
}

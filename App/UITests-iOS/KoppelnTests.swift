import XCTest

/// Koppeln fuer neue Nutzer (Auftrag Engine 56) gegen den Demo-Server (`werkzeuge/demo-server.sh`, http://127.0.0.1:8799,
/// Token "demo"): Erklaerung mit Geraetename, drei Wege zum Code, falscher Code -> Meldung direkt am Feld und ueber der
/// Tastatur sichtbar, Feld leer; dann den richtigen Code (aus `GET /pairing` des Demo-Servers) -> Mediathek.
///
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test … -only-testing:Cinevia-iOS-UITests/KoppelnTests
@MainActor
final class KoppelnTests: XCTestCase {
    nonisolated var demo: String { ProcessInfo.processInfo.environment["FILMHORT_DEMO"] ?? "http://127.0.0.1:8799" }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Wartende Kopplungen des Demo-Servers: (Geraetename, Code)
    nonisolated static func wartend(_ demo: String) async throws -> [(String, String)] {
        var r = URLRequest(url: URL(string: demo + "/api/v1/pairing")!)
        r.setValue("Bearer demo", forHTTPHeaderField: "Authorization")
        let (d, _) = try await URLSession.shared.data(for: r)
        let j = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        return (j?["eintraege"] as? [[String: Any]] ?? []).compactMap { e in
            guard let n = e["geraet_name"] as? String, let c = e["code"] as? String else { return nil }
            return (n, c)
        }
    }

    func testKoppelnMitErklaerungUndFehlerAmFeld() async throws {
        guard (try? await Self.wartend(demo)) != nil else { throw XCTSkip("Demo-Server unter \(demo) laeuft nicht") }
        let app = XCUIApplication()
        app.launchArguments = ["-ohne-server", "-wiederherstellen", "aus"]
        app.launch()
        let adresse = app.textFields["server_adresse"]
        XCTAssertTrue(adresse.waitForExistence(timeout: 15), "Server finden")
        XCTAssertTrue(element(app, "hilfe_server").exists, "Link: Noch keinen Server?")
        adresse.tap()
        adresse.typeText(demo + "\n")
        let feld = app.textFields["code"]
        XCTAssertTrue(feld.waitForExistence(timeout: 20), "Codefeld nach dem Verbinden")
        XCTAssertTrue(element(app, "koppel_erklaerung").exists, "Erklaerung, was der Code ist")
        let name = element(app, "koppel_geraetename")
        XCTAssertTrue(name.exists, "Geraetename, unter dem der Server den Code zeigt")
        let wartende = try await Self.wartend(demo)
        let geraet = try XCTUnwrap(wartende.first { name.label.contains("„\($0.0)“") || name.label.contains("“\($0.0)”") },
                                   "Der genannte Name (\(name.label)) steht beim Server: \(wartende.map(\.0))")
        // Wege zum Code (unterhalb, erst nach dem Rollen da)
        for id in ["server_seite_oeffnen", "befehl_kopplung", "weg_mcp", "hilfe_koppeln"] {
            for _ in 0..<6 where !element(app, id).exists { app.swipeUp() }
            XCTAssertTrue(element(app, id).exists, "Weg zum Code: \(id)")
        }
        // Falscher Code: Meldung am Feld, bei offener Tastatur sichtbar, Feld leer, Fokus bleibt
        let falsch = geraet.1 == "000000" ? "111111" : "000000"
        for _ in 0..<6 where !feld.isHittable { app.swipeDown() }
        feld.tap()
        feld.typeText(falsch)
        let bestaetigen = element(app, "bestaetigen")
        XCTAssertTrue(bestaetigen.isHittable, "Bestaetigen ueber der Tastatur")
        bestaetigen.tap()
        let meldung = element(app, "koppel_meldung")
        XCTAssertTrue(meldung.waitForExistence(timeout: 10), "Meldung am Codefeld")
        XCTAssertTrue(meldung.isHittable, "Meldung sichtbar (nicht unter der Tastatur): \(meldung.frame)")
        let tastatur = app.keyboards.firstMatch
        if tastatur.exists { XCTAssertLessThanOrEqual(meldung.frame.maxY, tastatur.frame.minY + 1, "Meldung ueber der Tastatur") }
        // Leer meldet das Feld seinen Platzhalter "Code (6 Ziffern)" als Wert
        XCTAssertFalse((feld.value as? String ?? "").contains(falsch), "Feld nach Fehler leer: \(feld.value ?? "-")")
        print("KOPPELN Meldung: \(meldung.label) Rahmen \(meldung.frame), Tastatur \(tastatur.exists ? "\(tastatur.frame)" : "zu")")
        // Richtiger Code
        if !tastatur.exists { feld.tap() }
        feld.typeText(geraet.1)
        bestaetigen.tap()
        let mediathek = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:'")).firstMatch
        XCTAssertTrue(mediathek.waitForExistence(timeout: 30), "Nach dem Koppeln die Mediathek")
    }
}

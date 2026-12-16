import XCTest

/// Anzeigekriterien (Inhalt anpassen): genau einmal beim Start der Wiedergabe gesetzt, bis zum Ende gehalten, bei
/// Oberflaechenaenderungen (Leiste, Spurenliste, Spulen, Pause, Einstellungen darueber) nicht angefasst; erst das Ende
/// der Wiedergabe gibt sie frei (2 s verzoegert). Mit HUD und nachgestellter Umschaltung (-anzeige-umschaltung-nachstellen:
/// Meldungen Start/Ende wie am Geraet), damit HUD und Diagnose die Umschaltung ueberstehen (Absturz mit -hud am Geraet).
///
///     TEST_RUNNER_FILMHORT_SPULMEDIUM=$PWD/build/spulen/lang.mkv xcodebuild test … -only-testing:Cinevia-tvOS-UITests/AnzeigeKriterienTests
@MainActor
final class AnzeigeKriterienTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_902

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func anzeige() throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/diagnose")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var daten: Data?
        let fertig = expectation(description: "diagnose")
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 15)
        let d = try XCTUnwrap(daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        return try XCTUnwrap(d["anzeige"] as? [String: Any])
    }

    func zahl(_ a: [String: Any], _ k: String) -> Int { a[k] as? Int ?? -1 }

    func testEinmalSetzenUndHalten() throws {
        guard let medium = env["FILMHORT_SPULMEDIUM"] else { throw XCTSkip("FILMHORT_SPULMEDIUM fehlt (build/spulen/lang.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-oeffnen", medium, "-hud", "-anzeige-umschaltung-nachstellen", "-steuerung-port", String(port),
                               "-steuerung-token", "t", "-einrichtung-hinweise", "aus"]
        app.launch()
        XCTAssertTrue(element(app, "zurueck").waitForExistence(timeout: 30), "Wiedergabe")
        XCTAssertTrue(element(app, "diagnose").waitForExistence(timeout: 5), "HUD an")
        // Waehrend der Umschaltung (2,9 s) laufen HUD und Diagnose weiter
        Thread.sleep(forTimeInterval: 1)
        let waehrend = try anzeige()
        print("ANZEIGE waehrend: laeuft \(waehrend["umschaltung_laeuft"] ?? "-"), veraltet \(waehrend["bildschirm_veraltet"] ?? "-")")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(app.state, .runningForeground, "App laeuft nach der Umschaltung mit HUD")

        // Oberflaeche: Leiste ein/aus, Spurenliste, Spulen, Pause, Weiter, Einstellungen und zurueck
        for _ in 0..<2 {
            remote.press(.select); Thread.sleep(forTimeInterval: 1)
            remote.press(.right); Thread.sleep(forTimeInterval: 0.6)
            remote.press(.playPause); Thread.sleep(forTimeInterval: 1)
            remote.press(.playPause); Thread.sleep(forTimeInterval: 1)
        }
        Thread.sleep(forTimeInterval: 6) // Leiste blendet aus
        let a = try anzeige()
        print("ANZEIGE nach Bedienung: gesetzt \(zahl(a, "kriterien_gesetzt_anzahl")), geloescht \(zahl(a, "kriterien_geloescht_anzahl")), "
              + "Aufrufe \(zahl(a, "kriterien_wunsch_aufrufe")), Umschaltungen \(zahl(a, "umschaltungen"))\n\((a["ereignisse"] as? [String] ?? []).joined(separator: "\n"))")
        XCTAssertEqual(zahl(a, "kriterien_gesetzt_anzahl"), 1, "einmal gesetzt")
        XCTAssertEqual(zahl(a, "kriterien_geloescht_anzahl"), 0, "nicht geloescht")
        XCTAssertEqual(zahl(a, "umschaltungen"), 1, "eine Umschaltung")
        XCTAssertEqual(a["kriterien_gesetzt"] as? Bool, true, "am Fenster gesetzt")
        XCTAssertEqual(a["kriterien_app"] as? Bool, true)

        // Ende der Wiedergabe: Menue, nach 2 s frei
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 0.8)
        if element(app, "zurueck").exists { remote.press(.menu) }
        Thread.sleep(forTimeInterval: 3.5)
        let e = try anzeige()
        print("ANZEIGE nach Ende: gesetzt \(e["kriterien_gesetzt"] ?? "-"), geloescht \(zahl(e, "kriterien_geloescht_anzahl"))")
        XCTAssertEqual(zahl(e, "kriterien_geloescht_anzahl"), 1, "am Ende einmal freigegeben")
        XCTAssertEqual(e["kriterien_gesetzt"] as? Bool, false)
        XCTAssertTrue((e["ereignisse"] as? [String] ?? []).contains { $0.contains("Kriterien geloescht (Grund: Wiedergabe-Ansicht geschlossen)") })
    }
}

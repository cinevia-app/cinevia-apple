import XCTest

/// Feedback & Support mit Diagnose-Anhang (Mac): nach einigen Sekunden Wiedergabe Hilfe > Feedback & Support, Haekchen
/// "Diagnose anhaengen" ist an, die Vorschau zeigt App, Geraet, Server, Anzeigemodus und DIAGNOSE-Zeilen, aber keine
/// Tokens und keine Nutzerpfade; aus und wieder an. Gesendet wird nicht (das legte ein echtes Ticket an).
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_SPULMEDIUM=$PWD/build/spulen/lang.mkv \
///       xcodebuild test … -scheme Cinevia-macOS -only-testing:Cinevia-macOS-UITests/FeedbackDiagnoseTests
@MainActor
final class FeedbackDiagnoseTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_893

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func diagnose() throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/diagnose")!, timeoutInterval: 15)
        r.setValue("Bearer uitest-geheim", forHTTPHeaderField: "Authorization")
        var daten: Data?
        let fertig = expectation(description: "diagnose")
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 20)
        return try XCTUnwrap(daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
    }

    func pruefeSauber(_ text: String, _ wo: String) {
        for verboten in ["/Users/", "Bearer ", "uitest-geheim", NSUserName()] where !verboten.isEmpty {
            XCTAssertFalse(text.contains(verboten), "\(wo): \(verboten) im Anhang")
        }
        for noetig in ["App: ", "Gerät: ", "Server: ", "Anzeigemodus: ", "DIAGNOSE "] {
            XCTAssertTrue(text.contains(noetig), "\(wo): \(noetig) fehlt")
        }
    }

    func testVorschauUndHaekchen() throws {
        guard let demo = env["FILMHORT_DEMO"], let medium = env["FILMHORT_SPULMEDIUM"] else {
            throw XCTSkip("FILMHORT_DEMO und FILMHORT_SPULMEDIUM fehlen")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", "demo", "-oeffnen", medium, "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", "uitest-geheim"]
        app.launch()
        app.activate()
        XCTAssertTrue(element(app, "abspielen_pause").waitForExistence(timeout: 30), "Wiedergabe")
        Thread.sleep(forTimeInterval: 64)

        // Ueber die Steuerung: was angehaengt wuerde
        let anhang = try XCTUnwrap(diagnose()["feedback_anhang"] as? String)
        print("FEEDBACK Anhang (Steuerung), \(anhang.count) Zeichen:\n\(anhang.prefix(900))")
        pruefeSauber(anhang, "Steuerung")
        XCTAssertGreaterThanOrEqual(anhang.components(separatedBy: "\nDIAGNOSE ").count - 1, 4, "einige DIAGNOSE-Zeilen")
        XCTAssertLessThanOrEqual(anhang.count, 9_800, "passt in eine Nachricht")
        XCTAssertTrue(anhang.contains("Letzte 60 DIAGNOSE-Zeilen"), "nach einer Minute alle 60 Zeilen ungekuerzt")

        // Formular: Hilfe > Feedback & Support
        let hilfe = app.menuBars.menuBarItems["Hilfe"].exists ? app.menuBars.menuBarItems["Hilfe"] : app.menuBars.menuBarItems["Help"]
        hilfe.click()
        let punkt = app.menuBars.menuItems["Feedback & Support …"]
        XCTAssertTrue(punkt.waitForExistence(timeout: 3), "Menuepunkt Feedback")
        punkt.click()
        let haken = element(app, "feedback_diagnose")
        XCTAssertTrue(haken.waitForExistence(timeout: 5), "Haekchen Diagnose anhaengen")
        print("FEEDBACK Haekchen: \(haken.value ?? "-")")
        XCTAssertEqual("\(haken.value ?? "")", "1", "Standard an")
        Thread.sleep(forTimeInterval: 1)
        element(app, "feedback_diagnose_vorschau").click()
        let text = element(app, "feedback_diagnose_text")
        XCTAssertTrue(text.waitForExistence(timeout: 5), "Vorschau")
        let gezeigt = "\(text.value ?? "")".isEmpty ? text.label : "\(text.value ?? "")"
        print("FEEDBACK Vorschau, \(gezeigt.count) Zeichen")
        pruefeSauber(gezeigt, "Vorschau")
        element(app, "feedback_diagnose_fertig").click()
        XCTAssertTrue(text.waitForNonExistence(timeout: 3))

        // Aus: Vorschau gesperrt, Einstellung aus; wieder an
        haken.click()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual("\(haken.value ?? "")", "0", "aus")
        XCTAssertFalse(element(app, "feedback_diagnose_vorschau").isEnabled, "Vorschau ohne Anhang gesperrt")
        haken.click()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual("\(haken.value ?? "")", "1", "wieder an")
    }
}

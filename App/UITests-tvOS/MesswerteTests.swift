import XCTest

/// Einblendung der Wiedergabe-Messwerte (Auftrag Engine 52): Startargument `-messwerte`, Tafel oben rechts mit Netz,
/// Demuxer, Puffer, Stocker, verworfenen Bildern und CPU, jede Sekunde neu. Medium wie SpulenTests
/// (build/spulen/lang.mkv) oder per `FILMHORT_MESSMEDIUM` eine Adresse (etwa das Blu-ray-Abbild am range-server).
@MainActor
final class MesswerteTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    func testMesswerteTafelZeigtZahlen() throws {
        guard let medium = env["FILMHORT_MESSMEDIUM"] ?? env["FILMHORT_SPULMEDIUM"] else {
            throw XCTSkip("FILMHORT_SPULMEDIUM fehlt (build/spulen/lang.mkv)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-oeffnen", medium, "-messwerte", "-steuerung-port", "47898", "-steuerung-token", "t",
                               "-einrichtung-hinweise", "aus"]
        app.launch()
        let tafel = app.descendants(matching: .any).matching(identifier: "wiedergabe_messwerte").firstMatch
        XCTAssertTrue(tafel.waitForExistence(timeout: 30), "Tafel der Messwerte")
        // Nach zwei Sekunden Wiedergabe stehen Zahlen da (erste Messung braucht einen Vergleich)
        let zahlen = NSPredicate(format: "label CONTAINS 'Demux' AND label CONTAINS 'Puffer' AND label CONTAINS 'CPU'")
        expectation(for: zahlen, evaluatedWith: tafel)
        waitForExpectations(timeout: 20)
        print("MESSWERTE-TAFEL \(tafel.label)")
        XCTAssertFalse(tafel.label.contains("warte auf Wiedergabe"))
    }
}

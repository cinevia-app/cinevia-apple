import XCTest

/// Fluessigkeit der Mediathek: rollt mit der Siri Remote einmal durch einen synthetischen Katalog (rund 660 Kacheln)
/// und schreibt die Messung der App (diagnose_lesen, "oberflaeche": verpasste Takte je Sekunde, laengster Ruckler,
/// Ruckelzeit) als FLUESSIGKEIT-Zeilen und, wenn FLUESSIGKEIT_DATEI gesetzt ist, als JSON in diese Datei.
///
///     DEMO_SYNTHETISCH=1600 DEMO_PORT=8797 werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_SYNTHETISCH=http://127.0.0.1:8797 TEST_RUNNER_FLUESSIGKEIT_DATEI=$PWD/build/fluessigkeit.json \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/FluessigkeitTests
@MainActor
final class FluessigkeitTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_893

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// Fokus aus der Steuerung (`diagnose_lesen.oberflaeche.fokus`, Fokus-Engine der App). Eine XCUI-Abfrage ueber den
    /// ganzen Baum laeuft bei 10.000 Titeln in die Zeitgrenze des Schnappschusses, `ansicht_lesen` liefert 1 MB
    /// Elemente aus dem Hauptfaden (Katalog-Last, Auftrag Engine 25 Punkt 3).
    func fokus(_ app: XCUIApplication) -> String {
        if let f = (try? oberflaeche())?["fokus"] as? String, !f.isEmpty { return f }
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let eigene = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return eigene.exists ? eigene.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    /// diagnose_lesen ueber die Steuerung der App (laeuft im Simulator auf dem Mac, also 127.0.0.1)
    func oberflaeche() throws -> [String: Any] {
        try XCTUnwrap(steuerung("diagnose")["oberflaeche"] as? [String: Any], "oberflaeche in diagnose_lesen")
    }

    /// GET /api/v1/<pfad> der Steuerung
    func steuerung(_ pfad: String) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/\(pfad)")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var daten: Data?
        let fertig = expectation(description: pfad)
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 15)
        return try XCTUnwrap(daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, pfad)
    }

    func testRollenDurch600Kacheln() throws {
        guard let server = env["FILMHORT_SYNTHETISCH"] else { throw XCTSkip("FILMHORT_SYNTHETISCH fehlt (DEMO_SYNTHETISCH=1600 werkzeuge/demo-server.sh)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", "t"]
        app.launch()
        let kachel = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:'")).firstMatch
        XCTAssertTrue(kachel.waitForExistence(timeout: 60), "Mediathek")
        Thread.sleep(forTimeInterval: 3)
        let start = fokus(app)
        print("FLUESSIGKEIT Start: \(start)")
        // Runter bis zum Ende: Zeile fuer Zeile, so schnell wie ein Mensch tippt (etwa 4 je Sekunde); alle 25 Druecke
        // nachsehen, ob sich der Fokus noch bewegt
        var druecke = 0, vorher = start
        let beginn = Date()
        while druecke < 400 {
            for _ in 0..<25 {
                remote.press(.down)
                Thread.sleep(forTimeInterval: 0.25)
            }
            druecke += 25
            let f = fokus(app)
            print("FLUESSIGKEIT nach \(druecke): \(f)")
            if f == vorher { break }
            vorher = f
        }
        let dauer = Date().timeIntervalSince(beginn)
        Thread.sleep(forTimeInterval: 1.5)
        let o = try oberflaeche()
        let g = try XCTUnwrap(o["gesamt"] as? [String: Any])
        print("FLUESSIGKEIT \(druecke) Druecke in \(Int(dauer)) s, Ende bei \(vorher)")
        print("FLUESSIGKEIT gesamt: \(g)")
        print("FLUESSIGKEIT rollvorgaenge: \(o["rollvorgaenge"] ?? "-"), takt_hz: \(o["takt_hz"] ?? "-")")
        if let datei = env["FLUESSIGKEIT_DATEI"] {
            var aus = o
            aus["druecke"] = druecke
            aus["dauer_s"] = (dauer * 10).rounded() / 10
            aus["ende"] = vorher
            aus["geraet"] = "tvOS-Simulator"
            let d = try JSONSerialization.data(withJSONObject: aus, options: [.prettyPrinted, .sortedKeys])
            try d.write(to: URL(fileURLWithPath: datei))
        }
        XCTAssertGreaterThan((g["sekunden"] as? Double) ?? 0, 5, "gerollt und gemessen")
        XCTAssertGreaterThan((g["takte"] as? Int) ?? 0, 100, "Takte gezaehlt")
    }
}

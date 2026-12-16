import XCTest

/// Ton mit gerundeten Zeitstempeln (Auftrag Engine 9, Punkt 0: Knacken bei allen Filmen am Apple TV). Testdaten/
/// ton_gerundet.mkv (werkzeuge/testdateien.sh 4d): DTS 5.1 und AAC in Matroska, Zeitstempel auf 1 ms. Die App spielt 8 s
/// je Spur; ueber die Steuerung (diagnose_lesen) muss jedes Paket an das vorige anschliessen: viele angeglichen, keine
/// echten Spruenge, keine Unterlaeufe, nie automatisch geleert. Hoeren kann der Test nicht; das ist Lauf AG am Geraet.
/// macOS: die Sandbox der App liest den Pfad nicht (wie in docs/spike-8-dts.md), dort uebersprungen.
@MainActor
final class TonZeitstempelTests: XCTestCase {
    let port = 47_905

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func lies(_ pfad: String, methode: String = "GET", koerper: [String: Any]? = nil) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 10)
        r.httpMethod = methode
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        if let koerper {
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var daten: Data?
        let fertig = expectation(description: pfad)
        URLSession.shared.dataTask(with: r) { d, _, _ in daten = d; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 15)
        return try XCTUnwrap(daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, pfad)
    }

    func testGerundeteZeitstempelSchliessenAn() throws {
        #if os(macOS)
        throw XCTSkip("Sandbox der Mac-App liest Testdaten/ nicht")
        #else
        let wurzel = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let medium = wurzel.appendingPathComponent("Testdaten/ton_gerundet.mkv")
        guard FileManager.default.fileExists(atPath: medium.path) else { throw XCTSkip("Testdaten/ton_gerundet.mkv fehlt (werkzeuge/testdateien.sh)") }
        let app = XCUIApplication()
        app.launchArguments = ["-oeffnen", medium.path, "-steuerung-port", String(port), "-steuerung-token", "t",
                               "-einrichtung-hinweise", "aus"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "zurueck").firstMatch.waitForExistence(timeout: 30), "Wiedergabe")
        // Spuren: zuerst die gewaehlte (DTS, ger), dann AAC
        let spuren = (try lies("/spuren")["spuren"] as? [[String: Any]] ?? []).filter { $0["art"] as? String == "audio" }
        XCTAssertEqual(spuren.count, 2, "zwei Tonspuren")
        for spur in spuren {
            let nummer = try XCTUnwrap(spur["nummer"] as? Int)
            _ = try lies("/tonspur", methode: "POST", koerper: ["spur": nummer])
            Thread.sleep(forTimeInterval: 8)
            let d = try lies("/diagnose")
            let ab = try XCTUnwrap(d["audioBuffer"] as? [String: Any], "audioBuffer")
            let angeglichen = ab["retimed"] as? Int ?? 0, spruenge = ab["discontinuities"] as? Int ?? -1
            let unterlaeufe = ab["underruns"] as? Int ?? -1, geleert = ab["autoFlushes"] as? Int ?? -1
            print("TONZEIT Spur \(nummer) \(spur["codec"] ?? "?"): \(d["audioFormat"] ?? "?"), angeglichen \(angeglichen), Spruenge \(spruenge), "
                  + "Unterlaeufe \(unterlaeufe), geleert \(geleert), Takt \(d["time"] ?? "?")")
            XCTAssertGreaterThan(angeglichen, 100, "Spur \(nummer): Zeitstempel angeglichen")
            XCTAssertEqual(spruenge, 0, "Spur \(nummer): keine echten Spruenge")
            XCTAssertEqual(unterlaeufe, 0, "Spur \(nummer): keine Unterlaeufe")
            XCTAssertEqual(geleert, 0, "Spur \(nummer): nie automatisch geleert")
        }
        #endif
    }
}

import XCTest

/// Begleitton (Auftrag Engine 54): die App meldet DTS als eingeschraenkt, nimmt die Begleitton-Spur des Angebots (Ton
/// aus einer Tondatei, Bild aus der Fassung) und schreibt Tonweg und Ton-Bild-Versatz in den Messlauf. Gegen die
/// Begleitton-Attrappe vor dem Demo-Server (der Beispielserver kann den Begleitton noch nicht):
///
///     werkzeuge/demo-server.sh --hintergrund
///     werkzeuge/begleitton-attrappe.py &
///     TEST_RUNNER_FILMHORT_BEGLEITTON=http://127.0.0.1:8790 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/BegleittonLaufTests
@MainActor
final class BegleittonLaufTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Steuerung der Attrappe (Modus, Zaehler)
    func attrappe(_ basis: String, _ pfad: String, koerper: [String: Any]? = nil) throws -> [String: Any] {
        var r = URLRequest(url: try XCTUnwrap(URL(string: basis + pfad)))
        if let koerper {
            r.httpMethod = "POST"
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var letzter = "-"
        for versuch in 1...3 {
            var ergebnis: Data?
            var status = 0
            let fertig = expectation(description: "\(pfad) \(versuch)")
            URLSession.shared.dataTask(with: r) { d, a, f in
                ergebnis = d
                status = (a as? HTTPURLResponse)?.statusCode ?? 0
                if let f { letzter = "\(f)" }
                fertig.fulfill()
            }.resume()
            wait(for: [fertig], timeout: 10)
            if status == 200, let d = ergebnis, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return o }
            letzter = "HTTP \(status) \(String(decoding: ergebnis ?? Data(), as: UTF8.self).prefix(200)) \(letzter)"
            Thread.sleep(forTimeInterval: 1)
        }
        XCTFail("Attrappe \(pfad): \(letzter)")
        return [:]
    }

    func starte(_ basis: String, _ weitere: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-server", basis, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-messwerte",
                               "-diag.abspielen", "tit-2001", "-diag.protokoll", "1", "-diag.wach", "0",
                               "-app.hls_abbild", "NO"] + weitere
        app.launch()
        return app
    }

    /// Wiedergabe vorbei: die Tafel der Messwerte ist weg (der Startbildschirm liegt schon unter dem Spieler)
    func warteAufEnde(_ app: XCUIApplication, _ frist: TimeInterval) {
        let weg = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element(app, "wiedergabe_messwerte"))
        XCTAssertEqual(XCTWaiter().wait(for: [weg], timeout: frist), .completed, "Wiedergabe endet nach der Dauer")
    }

    func letzterLauf(seit: Date) throws -> (URL, [String: Any]) {
        var gefunden: URL?
        for _ in 0..<120 where gefunden == nil {
            gefunden = Self.diagnoseOrdner(seit: seit)
            if gefunden == nil { Thread.sleep(forTimeInterval: 0.5) }
        }
        let ordner = try XCTUnwrap(gefunden, "fertiges letzter-lauf.json im Container der App")
        let z = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: ordner.appendingPathComponent("letzter-lauf.json"))) as? [String: Any])
        print("LETZTER-LAUF \(z)")
        return (ordner, z)
    }

    /// Wie `DiagnoseLaufTests.diagnoseOrdner`: unter den Geschwistern des eigenen Containers der mit dem neuesten fertigen
    /// `letzter-lauf.json`
    static func diagnoseOrdner(seit: Date) -> URL? {
        let fm = FileManager.default
        let eigener = URL(fileURLWithPath: NSHomeDirectory())
        let alle = (try? fm.contentsOfDirectory(at: eigener.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        var beste: (URL, Date)?
        for c in alle {
            for teil in ["Documents/Diagnose", "Library/Caches/Diagnose"] {
                let o = c.appendingPathComponent(teil)
                let d = o.appendingPathComponent("letzter-lauf.json")
                guard let a = try? fm.attributesOfItem(atPath: d.path), let m = a[.modificationDate] as? Date, m >= seit,
                      let z = try? JSONSerialization.jsonObject(with: Data(contentsOf: d)) as? [String: Any],
                      z["ergebnis"] as? String != "laeuft" else { continue }
                if beste == nil || m > beste!.1 { beste = (o, m) }
            }
        }
        return beste?.0
    }

    /// Begleitton gewaehlt und gespielt, `audio_eingeschraenkt` gemeldet, Versatz nach Start und Spulen im Ziel
    func testBegleittonImMesslauf() throws {
        guard let basis = env["FILMHORT_BEGLEITTON"] else { throw XCTSkip("FILMHORT_BEGLEITTON fehlt (Begleitton-Attrappe)") }
        _ = try attrappe(basis, "/attrappe/modus", koerper: ["modus": "an"])
        _ = try attrappe(basis, "/attrappe/zuruecksetzen", koerper: [:])
        let beginn = Date()
        let app = starte(basis, ["-diag.dauer", "9", "-diag.schritt", "3", "-diag.spulen", "1"])
        XCTAssertTrue(element(app, "wiedergabe_messwerte").waitForExistence(timeout: 40), "Wiedergabe startet ohne Eingabe")
        warteAufEnde(app, 90)
        let (ordner, z) = try letzterLauf(seit: beginn)
        XCTAssertEqual(z["tonweg"] as? String, "begleitton_eigene", "Tonweg")
        XCTAssertEqual(z["ergebnis"] as? String, "ok", "Fehler: \(z["fehler"] ?? "-")")
        let versatz = try XCTUnwrap(z["versatz"] as? [[String: Any]], "Versatz je Ereignis")
        let ereignisse = versatz.compactMap { $0["ereignis"] as? String }
        XCTAssertTrue(ereignisse.contains("start") && ereignisse.contains("spulen"), "\(ereignisse)")
        for v in versatz {
            XCTAssertEqual(v["methode"] as? String, "begleitton_gegen_original", "\(v)")
            XCTAssertEqual(v["im_ziel"] as? Bool, true, "\(v)")
            XCTAssertLessThanOrEqual(abs(v["versatz_ms"] as? Double ?? 99), 20, "\(v)")
        }
        // Protokoll: Tonweg- und Versatz-Ereignisse, Aushandeln nennt den Begleitton
        let name = try XCTUnwrap(z["protokoll"] as? String)
        let zeilen = try String(contentsOf: ordner.appendingPathComponent(name), encoding: .utf8).split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let arten = Set(zeilen.compactMap { $0["ereignis"] as? String })
        for e in ["tonweg", "versatz", "spulen"] { XCTAssertTrue(arten.contains(e), "Ereignis \(e)") }
        XCTAssertTrue((z["aushandeln"] as? String ?? "").contains("Begleitton ger dat-begleitton#20001"), "\(z["aushandeln"] ?? "-")")
        // Die App meldet DTS als eingeschraenkt und hat die Tondatei gelesen
        let stand = try attrappe(basis, "/attrappe/stand")
        XCTAssertGreaterThanOrEqual(stand["mit_einschraenkung"] as? Int ?? 0, 1)
        XCTAssertEqual(stand["einschraenkung"] as? [String], ["dts", "dtshd"])
        XCTAssertGreaterThanOrEqual(stand["stream_anfragen"] as? Int ?? 0, 1)
    }

    /// Tondatei nicht lesbar: die Wiedergabe laeuft mit der Originalspur weiter, der Hinweis steht sichtbar oben, der
    /// Messlauf nennt den Fehler
    func testTondateiNichtErreichbarSichtbar() throws {
        guard let basis = env["FILMHORT_BEGLEITTON"] else { throw XCTSkip("FILMHORT_BEGLEITTON fehlt (Begleitton-Attrappe)") }
        _ = try attrappe(basis, "/attrappe/modus", koerper: ["modus": "kaputt"])
        defer { _ = try? attrappe(basis, "/attrappe/modus", koerper: ["modus": "an"]) }
        let beginn = Date()
        let app = starte(basis, ["-diag.dauer", "8"])
        XCTAssertTrue(element(app, "ton_eingeschraenkt").waitForExistence(timeout: 40), "Hinweis ueber dem Bild")
        warteAufEnde(app, 90)
        let (_, z) = try letzterLauf(seit: beginn)
        XCTAssertEqual(z["tonweg"] as? String, "selbe_datei", "Originalspur spielt")
        let fehler = (z["fehler"] as? [String]) ?? []
        XCTAssertTrue(fehler.contains { $0.hasPrefix("Begleitton: Tondatei nicht erreichbar") }, "\(fehler)")
        XCTAssertGreaterThanOrEqual(z["sekunden"] as? Int ?? 0, 3, "Wiedergabe lief")
    }
}

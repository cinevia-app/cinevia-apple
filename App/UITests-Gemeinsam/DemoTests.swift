import XCTest

/// Demo-Modus (App Review, Richtlinie 2.1; DemoModus.swift): Erststart ohne Server, "Demo ansehen", Mediathek mit dem
/// eingebauten Katalog, Serie, Detailseite, Abspielen des eingebauten Clips, Einstellungen. Braucht keinen Server und
/// kein Netz. Navigiert wird ueber die Steuerung der App (wie StoreBilderTests), damit der Weg auf tvOS, iOS und macOS
/// derselbe ist; geprueft wird zusaetzlich, dass der Knopf auf dem Bildschirm steht.
///
///     xcodebuild test -scheme Cinevia-tvOS -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' \
///       -only-testing:Cinevia-tvOS-UITests/DemoTests
@MainActor
final class DemoTests: XCTestCase {
    let port = 47883
    let token = "demotest"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testDemoOhneServer() async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ohne-server", "-einrichtung-hinweise", "aus", "-wiederherstellen", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token]
        app.launch()
        XCTAssertTrue(element(app, "demo").waitForExistence(timeout: 30), "Knopf Demo ansehen beim Erststart")

        let mediathek = try await steuere(["aktivieren": "demo"])
        XCTAssertEqual(mediathek["bildschirm"] as? String, "mediathek", "Demo oeffnet die Mediathek")
        XCTAssertEqual(mediathek["titel"] as? String, "Demo")
        let ids = (mediathek["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        XCTAssertTrue(ids.contains("titel:tit-2001"), "Film aus dem Demo-Katalog: \(ids.prefix(40))")
        XCTAssertTrue(ids.contains("serie:ser-n-hafenamt-lindholm"), "Serie aus dem Demo-Katalog")
        XCTAssertTrue(element(app, "titel:tit-2001").waitForExistence(timeout: 15), "Kachel auf dem Bildschirm")

        // Serie mit Folgen
        let serie = try await steuere(["aktivieren": "serie:ser-n-hafenamt-lindholm"])
        let folgen = (serie["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.filter { $0.hasPrefix("folge:") }
        XCTAssertFalse(folgen.isEmpty, "Folgen der Demo-Serie")
        print("DEMO Folgen: \(folgen)")

        // Film: Detailseite mit Fassung, Abspielen des eingebauten Clips
        _ = try await steuere(["bildschirm": "mediathek"])
        let detail = try await steuere(["aktivieren": "titel:tit-2001"])
        let knoepfe = (detail["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        XCTAssertTrue(knoepfe.contains("abspielen:dat-2001"), "Abspielen auf der Detailseite: \(knoepfe)")
        _ = try await steuere(["aktivieren": "abspielen:dat-2001"])
        var position = 0.0
        for _ in 0..<20 where position < 1 {
            try await Task.sleep(for: .seconds(0.5))
            position = (try await lies("/zustand"))["position"] as? Double ?? 0
        }
        XCTAssertGreaterThan(position, 1, "Clip laeuft")
        print("DEMO Wiedergabe bei \(position) s")

        // Einstellungen erreichbar
        let einstellungen = try await steuere(["bildschirm": "einstellungen"])
        XCTAssertEqual(einstellungen["bildschirm"] as? String, "einstellungen")

        // Demo beenden: zurueck auf den Server-Bildschirm, Demo wieder anbietbar
        let ende = try await steuere(["aktivieren": "demo_beenden"])
        XCTAssertEqual(ende["bildschirm"] as? String, "server", "Nach Demo beenden: Server finden")
        XCTAssertTrue(element(app, "demo").waitForExistence(timeout: 15), "Demo wieder angeboten")
    }

    @discardableResult
    func steuere(_ anfrage: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/ansicht")!, timeoutInterval: 40)
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: anfrage)
        let (daten, antwort) = try await URLSession.shared.data(for: r)
        let status = (antwort as? HTTPURLResponse)?.statusCode ?? 0
        XCTAssertEqual(status, 200, "\(anfrage): \(String(decoding: daten, as: UTF8.self).prefix(300))")
        try await Task.sleep(for: .seconds(1))
        return try JSONSerialization.jsonObject(with: daten) as? [String: Any] ?? [:]
    }

    func lies(_ pfad: String) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1" + pfad)!, timeoutInterval: 20)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (daten, _) = try await URLSession.shared.data(for: r)
        return try JSONSerialization.jsonObject(with: daten) as? [String: Any] ?? [:]
    }
}

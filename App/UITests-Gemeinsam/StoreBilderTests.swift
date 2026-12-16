import XCTest

/// Bilder fuer die Store-Seiten (werkzeuge/screenshots.sh): Start, Bibliothek, Film mit Fassung und Ton, Serie,
/// Einstellungen.
/// Gleich auf tvOS, iOS (iPhone, iPad) und macOS. Navigiert wird ueber die Steuerung der App
/// (`POST /api/v1/ansicht` mit `aktivieren`, wie ansicht_navigieren), nicht ueber Tippen, Fernbedienung oder
/// Tastatur: so ist der Weg auf allen Plattformen derselbe und haengt nicht an der Sprache.
/// Jedes Bild haengt als Anhang "storebild-<nr>-<name>" am Ergebnis; das Skript holt es mit xcresulttool.
///
/// Laeuft nur mit TEST_RUNNER_FILMHORT_STOREBILDER=1 (und Server wie die anderen UI-Tests), sonst uebersprungen.
@MainActor
final class StoreBilderTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47881
    let token = "storebilder"

    override func setUp() async throws {
        continueAfterFailure = true
    }

    func testStoreBilder() async throws {
        guard env["FILMHORT_STOREBILDER"] == "1" else { throw XCTSkip("FILMHORT_STOREBILDER nicht gesetzt") }
        guard let server = env["FILMHORT_SERVER"], let serverToken = env["FILMHORT_TOKEN"] else {
            throw XCTSkip("FILMHORT_SERVER bzw. FILMHORT_TOKEN fehlen")
        }
        let serie = env["FILMHORT_STOREBILD_SERIE"] ?? "ser-4087"
        let folge = env["FILMHORT_STOREBILD_FOLGE"] ?? "tit-270"
        let film = env["FILMHORT_STOREBILD_FILM"] ?? "tit-2004"

        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "start", "-einrichtung-hinweise", "aus", "-fernsteuerung-plakette", "aus", "-server", server, "-server-token", serverToken,
                               "-steuerung-port", String(port), "-steuerung-token", token]
            + (env["FILMHORT_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'start_'")).firstMatch
            .waitForExistence(timeout: 40), "Startseite")
        try await warteAufPoster()
        bild("01-start")

        try await aktiviere("bereich:bibliothek")
        let kachel = app.descendants(matching: .any).matching(identifier: "serie:\(serie)").firstMatch
        XCTAssertTrue(kachel.waitForExistence(timeout: 40), "Bibliothek")
        try await warteAufPoster()
        bild("02-bibliothek")

        try await aktiviere("titel:\(film)")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'fassung:'")).firstMatch
            .waitForExistence(timeout: 15), "Filmdetail mit Fassung")
        try await Task.sleep(for: .seconds(3))
        bild("03-film")

        try await steuere(["bildschirm": "mediathek"])
        try await aktiviere("bereich:bibliothek")
        try await aktiviere("serie:\(serie)")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "folge:\(folge)").firstMatch.waitForExistence(timeout: 15), "Serie")
        try await Task.sleep(for: .seconds(2))
        bild("04-serie")

        // Einstellungen ueber den Bildschirm-Wechsel der Steuerung (wie ansicht_navigieren mit bildschirm)
        try await steuere(["bildschirm": "einstellungen"])
        try await Task.sleep(for: .seconds(2))
        bild("05-einstellungen")
    }

    /// Kurz warten, bis die sichtbaren Poster geladen sind (sie kommen einzeln vom Server)
    func warteAufPoster() async throws {
        try await Task.sleep(for: .seconds(6))
    }

    func bild(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "storebild-\(name)"
        a.lifetime = .keepAlways
        add(a)
    }

    /// Element ueber die Steuerung der App aktivieren (wie ein Klick); Fehler der Steuerung lassen den Test scheitern
    func aktiviere(_ id: String) async throws {
        try await steuere(["aktivieren": id])
    }

    func steuere(_ anfrage: [String: String]) async throws {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/ansicht")!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: anfrage)
        let (daten, antwort) = try await URLSession.shared.data(for: r)
        let status = (antwort as? HTTPURLResponse)?.statusCode ?? 0
        XCTAssertEqual(status, 200, "\(anfrage): \(String(decoding: daten, as: UTF8.self).prefix(300))")
        try await Task.sleep(for: .seconds(1.5))
    }
}

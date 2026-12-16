import XCTest

/// Zustand wiederherstellen, Mediathek (Auftrag Engine 29, Punkt 3): Suche, Filter, Sortierung und Rollposition
/// ueberstehen das Beenden der App (wie tvOS und iOS, die sie aus dem Speicher werfen). Gegen einen synthetischen
/// Katalog (rund 1600 Titel), damit sich rollen laesst:
///
///     DEMO_SYNTHETISCH=1600 DEMO_PORT=8781 werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_SYNTHETISCH=http://127.0.0.1:8781 xcodebuild test … -only-testing:…/WiederherstellenTests
///
/// Erster Start mit `-wiederherstellen aus` (schreibt, stellt nichts her), zweiter mit `-wiederherstellen an`.
/// Gerollt wird mit der Eingabe der Plattform (Wischen bzw. Siri Remote), geprueft ueber diagnose_lesen
/// (`wiederherstellung`) und ansicht_lesen.
@MainActor
final class WiederherstellenTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_888
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    func steuerung(_ methode: String, _ pfad: String, _ koerper: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 30)
        r.httpMethod = methode
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let koerper {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
        }
        var letzter = ""
        for _ in 0..<30 {
            do {
                let (d, a) = try await URLSession.shared.data(for: r)
                let status = (a as? HTTPURLResponse)?.statusCode ?? 0
                XCTAssertEqual(status, 200, "\(methode) \(pfad): \(String(decoding: d, as: UTF8.self).prefix(300))")
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                letzter = "\(error)"
                try await Task.sleep(for: .seconds(1))  // Steuerung startet noch
            }
        }
        XCTFail("Steuerung nicht erreichbar: \(letzter)")
        return [:]
    }

    func starte(_ server: String, wiederherstellen: Bool) async throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token,
                               "-wiederherstellen", wiederherstellen ? "an" : "aus"]
        app.launch()
        // Mediathek mit Kacheln. Steht der Start woanders (Stand eines frueheren Tests, Auswahl), erst nach 5 s ueber die
        // Steuerung in die Mediathek: beim Wiederherstellen soll der gemerkte Pfad zuerst wirken.
        var zuletzt = ""
        for n in 0..<60 {
            let a = try await steuerung("GET", "/ansicht")
            let ids = ((a["elemente"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
            let bildschirm = a["bildschirm"] as? String ?? "-"
            if bildschirm == "mediathek", ids.contains(where: { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") }) { return app }
            // Wiedergabe eines frueheren Tests im Stand: die Karte "Weiterschauen bei …?" fragt; hier die Mediathek
            if ids.contains("wiederherstellen_mediathek") {
                try await steuerung("POST", "/ansicht", ["aktivieren": "wiederherstellen_mediathek"])
                continue
            }
            zuletzt = "\(bildschirm), \(ids.prefix(8))"
            if n == 10, bildschirm != "mediathek" { try await steuerung("POST", "/ansicht", ["bildschirm": "mediathek"]) }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("Mediathek ohne Kacheln: \(zuletzt)")
        return app
    }

    func wiederherstellung() async throws -> [String: Any] {
        (try await steuerung("GET", "/diagnose")["wiederherstellung"] as? [String: Any]) ?? [:]
    }

    func elemente() async throws -> [String: [String: Any]] {
        let a = try await steuerung("GET", "/ansicht")
        var r: [String: [String: Any]] = [:]
        for e in (a["elemente"] as? [[String: Any]]) ?? [] { if let id = e["id"] as? String { r[id] = e } }
        return r
    }

    /// Mit der Eingabe der Plattform nach unten rollen
    func rolleRunter(_ app: XCUIApplication, _ n: Int) async throws {
        #if os(tvOS)
        for _ in 0..<n {
            XCUIRemote.shared.press(.down)
            try await Task.sleep(for: .milliseconds(350))
        }
        #else
        for _ in 0..<n { app.swipeUp() }
        #endif
        try await Task.sleep(for: .seconds(2))  // Rollen beendet: das Raster merkt die Kachel
    }

    /// Filter Filme, Sortierung nach Jahr, gerollt; nach dem Neustart dieselbe Liste an derselben Stelle
    func testFilterSortierungUndRollposition() async throws {
        guard let server = env["FILMHORT_SYNTHETISCH"] else { throw XCTSkip("FILMHORT_SYNTHETISCH fehlt (DEMO_SYNTHETISCH=1600 werkzeuge/demo-server.sh)") }
        var app = try await starte(server, wiederherstellen: false)
        try await steuerung("POST", "/ansicht", ["aktivieren": "filter"])  // alle -> filme
        let mitSortierung = try await elemente()["sortierung"] != nil
        if mitSortierung { try await steuerung("POST", "/ansicht", ["aktivieren": "sortierung"]) }  // Katalog -> jahr
        try await Task.sleep(for: .seconds(2))
        try await rolleRunter(app, 6)
        var w = try await wiederherstellung()
        let gespeichert = try XCTUnwrap(w["gespeicherte_mediathek"] as? [String: Any], "\(w)")
        let oben = try XCTUnwrap(gespeichert["oben"] as? String, "Rollposition gemerkt: \(w)")
        XCTAssertEqual(gespeichert["filter"] as? String, "filme")
        let sortierung = gespeichert["sortierung"] as? String
        if mitSortierung { XCTAssertEqual(sortierung, "jahr") }
        XCTAssertEqual(w["sichtbar_oben"] as? String, oben)
        // Kurz warten (Schreiben im Hintergrund), dann beenden wie das System
        try await Task.sleep(for: .seconds(1))
        app.terminate()

        app = try await starte(server, wiederherstellen: true)
        for _ in 0..<40 {
            w = try await wiederherstellung()
            if w["roll_ergebnis"] as? String != nil { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let wieder = try XCTUnwrap(w["mediathek_wiederhergestellt"] as? [String: Any], "\(w)")
        XCTAssertEqual(wieder["filter"] as? String, "filme")
        XCTAssertEqual(wieder["oben"] as? String, oben)
        if mitSortierung { XCTAssertEqual(wieder["sortierung"] as? String, sortierung) }
        let ergebnis = w["roll_ergebnis"] as? String ?? ""
        #if os(tvOS)
        XCTAssertTrue(ergebnis.hasPrefix("fokus \(oben)"), ergebnis)
        var fokus: String?
        for _ in 0..<20 {
            fokus = try await steuerung("GET", "/ansicht")["fokus"] as? String
            if fokus == oben { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(fokus, oben, "Fokus auf der gemerkten Kachel")
        #else
        XCTAssertTrue(ergebnis.hasPrefix("gerollt \(oben)"), ergebnis)
        #endif
        let e = try await elemente()
        XCTAssertEqual(e["filter"]?["text"] as? String, "filme")
        if mitSortierung { XCTAssertEqual(e["sortierung"]?["text"] as? String, sortierung) }
        // Die Kachel ist auf dem Bildschirm (nicht nur in der Liste)
        let k = element(app, oben)
        XCTAssertTrue(k.waitForExistence(timeout: 10), oben)
        XCTAssertTrue(app.frame.intersects(k.frame), "Kachel \(oben) im Bild: \(k.frame) in \(app.frame)")
        // Rollen merkt die neue Stelle wieder (nach dem Wiederherstellen)
        try await rolleRunter(app, 3)
        w = try await wiederherstellung()
        XCTAssertNotNil((w["gespeicherte_mediathek"] as? [String: Any])?["oben"] as? String)
        app.terminate()
    }

    /// Suche und Filter; die Rollposition der vorigen Liste gilt danach nicht mehr (Liste beginnt oben)
    func testSucheUndFilter() async throws {
        guard let server = env["FILMHORT_SYNTHETISCH"] else { throw XCTSkip("FILMHORT_SYNTHETISCH fehlt (DEMO_SYNTHETISCH=1600 werkzeuge/demo-server.sh)") }
        var app = try await starte(server, wiederherstellen: false)
        try await rolleRunter(app, 4)
        try await steuerung("POST", "/ansicht", ["aktivieren": "filter"])  // alle -> filme
        try await steuerung("POST", "/ansicht", ["suche": "Winter"])
        // Suche wird nach 1 s Ruhe gemerkt
        var w: [String: Any] = [:]
        for _ in 0..<20 {
            w = try await wiederherstellung()
            if (w["gespeicherte_mediathek"] as? [String: Any])?["suche"] as? String == "Winter" { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let g = try XCTUnwrap(w["gespeicherte_mediathek"] as? [String: Any], "\(w)")
        XCTAssertEqual(g["suche"] as? String, "Winter")
        XCTAssertEqual(g["filter"] as? String, "filme")
        let vorher = try await elemente().keys.filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") }.sorted()
        XCTAssertFalse(vorher.isEmpty, "Suche Winter mit Filter filme hat Treffer")
        #if os(tvOS)
        // tvOS behaelt den Fokus auf einer Kachel, die auch in der neuen Liste steht; rollt das Raster danach zu ihr, ist
        // sie die gemerkte Stelle (Rollenden aus der Zeit vor dem Wechsel verwirft das Raster). Nie eine Kachel, die es
        // in der neuen Liste nicht gibt (docs/offen.md 1p).
        if let oben = g["oben"] as? String {
            XCTAssertTrue(vorher.contains(oben), "gemerkte Kachel steht in der neuen Liste: \(oben), Liste \(vorher.prefix(12))")
        }
        #else
        XCTAssertNil(g["oben"] as? String, "neue Liste beginnt oben: \(g)")
        #endif
        app.terminate()

        app = try await starte(server, wiederherstellen: true)
        var e: [String: [String: Any]] = [:]
        for _ in 0..<30 {
            e = try await elemente()
            if e["suche"]?["text"] as? String == "Winter" { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(e["suche"]?["text"] as? String, "Winter", "Suche wieder da")
        XCTAssertEqual(e["filter"]?["text"] as? String, "filme")
        for _ in 0..<20 {
            let nachher = try await elemente().keys.filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") }.sorted()
            if nachher == vorher { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let nachher = try await elemente().keys.filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") }.sorted()
        XCTAssertEqual(nachher, vorher, "dieselben Treffer")
        w = try await wiederherstellung()
        if let oben = g["oben"] as? String {
            // tvOS mit gemerkter Kachel der neuen Liste: die Wiederherstellung rollt dorthin und setzt den Fokus
            for _ in 0..<30 where w["roll_ziel"] as? String != nil {
                try await Task.sleep(for: .milliseconds(500))
                w = try await wiederherstellung()
            }
            XCTAssertNil(w["roll_ziel"] as? String, "Rollziel erledigt: \(w)")
            XCTAssertTrue((w["roll_ergebnis"] as? String)?.hasPrefix("fokus \(oben)") == true, "Fokus wieder auf \(oben): \(w)")
        } else {
            XCTAssertNil(w["roll_ziel"] as? String, "kein Rollziel")
        }
        app.terminate()
    }
}

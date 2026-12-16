import XCTest

/// Einstellungen > Server-Stand > Quellen: Links der Quelle (`Quelle.links`, Server ab 1d90169; Auftrag Engine 41,
/// Punkt 1). Im Kopf der Quelle steht die Zahl ("4 Links, 2 nicht verfolgt"), "Links anzeigen" klappt je Link eine
/// Zeile auf: Pfad → Ziel, Art · verfolgt oder warum nicht. Ein Grund, den die App nicht kennt, steht mit seinem Code da.
/// Dazu `Quelle.nicht_lesbar` (Server-Sitzung 65): Zahl und Hinweis auf die Rechte unter dem Kopf der Quelle.
/// Gegen `werkzeuge/bilder-quellen-attrappe.py` (der Beispielserver nennt keine Links); nur lesen.
///
///     werkzeuge/demo-server.sh --hintergrund
///     werkzeuge/bilder-quellen-attrappe.py &
///     TEST_RUNNER_FILMHORT_BILDER=http://127.0.0.1:8792 xcodebuild test … -only-testing:Cinevia-tvOS-UITests/QuellenLinksTests
@MainActor
final class QuellenLinksTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47897
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    func steuerung(_ methode: String, _ pfad: String, _ koerper: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 60)
        r.httpMethod = methode
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let koerper {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
        }
        var letzter = ""
        for _ in 0..<20 {
            do {
                let (d, _) = try await URLSession.shared.data(for: r)
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                letzter = "\(error)"
                try await Task.sleep(for: .seconds(1))
            }
        }
        XCTFail("Steuerung nicht erreichbar: \(letzter)")
        return [:]
    }

    /// Zeilen ausserhalb des Bildes stehen nicht im Baum: wischen bzw. mit der Fernbedienung nach unten
    func finde(_ app: XCUIApplication, _ id: String, timeout: Double = 15) -> Bool {
        let e = element(app, id)
        if e.waitForExistence(timeout: timeout / 3) { return true }
        #if os(iOS)
        for _ in 0..<8 where !e.exists {
            app.swipeUp(velocity: .slow)
            if e.waitForExistence(timeout: 1.5) { return true }
        }
        #elseif os(tvOS)
        for _ in 0..<25 where !e.exists {
            XCUIRemote.shared.press(.down)
            if e.waitForExistence(timeout: 1) { return true }
        }
        #endif
        return e.waitForExistence(timeout: timeout / 3)
    }

    func quelle() async throws -> [String: Any] {
        let l = try await steuerung("GET", "/server/quellen")["eintraege"] as? [[String: Any]] ?? []
        return l.first { ($0["links"] as? [[String: Any]])?.isEmpty == false } ?? [:]
    }

    func elemente() async throws -> [[String: Any]] {
        try await steuerung("GET", "/ansicht")["elemente"] as? [[String: Any]] ?? []
    }

    func testLinksDerQuelle() async throws {
        guard let server = env["FILMHORT_BILDER"] else { throw XCTSkip("FILMHORT_BILDER fehlt (bilder-quellen-attrappe.py)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token]
        app.launch()
        var bildschirm = ""
        for _ in 0..<60 where bildschirm != "mediathek" {
            try await Task.sleep(for: .seconds(0.5))
            bildschirm = try await steuerung("GET", "/ansicht")["bildschirm"] as? String ?? ""
        }
        XCTAssertEqual(bildschirm, "mediathek")
        try await steuerung("POST", "/ansicht", ["bildschirm": "server_stand"])

        // Zahlen: quellen_lesen nennt alle Links, auch wenn die Liste zu ist
        var q: [String: Any] = [:]
        for _ in 0..<40 where q.isEmpty {
            q = try await quelle()
            if q.isEmpty { try await Task.sleep(for: .seconds(0.5)) }
        }
        let id = try XCTUnwrap(q["id"] as? String, "eine Quelle mit links in quellen_lesen")
        let links = q["links"] as? [[String: Any]] ?? []
        XCTAssertEqual(links.count, 4, "\(q)")
        XCTAssertEqual(q["links_text"] as? String, "4 Links, 2 nicht verfolgt")
        XCTAssertEqual(q["links_nicht_verfolgt"] as? Int, 2)
        XCTAssertEqual(q["links_offen"] as? Bool, false)
        XCTAssertEqual(links[0]["text"] as? String, "Ordner · verfolgt", "\(links[0])")
        XCTAssertEqual(links[0]["ziel"] as? String, "/media/raid2/serien-archiv")
        XCTAssertEqual(links[1]["text"] as? String, "Datei · verfolgt", "\(links[1])")
        XCTAssertEqual(links[2]["text"] as? String, "Ordner · nicht verfolgt: Ziel fehlt", "\(links[2])")
        XCTAssertEqual(links[2]["grund"] as? String, "ziel_fehlt")
        XCTAssertEqual(links[3]["text"] as? String, "Ordner · nicht verfolgt: kuenftiger_grund", "unbekannter Grund mit seinem Code")
        // Nicht lesbare Dateien (Server-Sitzung 65, `Quelle.nicht_lesbar`; die Attrappe nennt 143 wie der Pi in Lauf 59)
        XCTAssertEqual(q["nicht_lesbar"] as? Int, 143, "\(q)")
        let nichtLesbar = "143 Dateien für den Server nicht lesbar: Der Dienst braucht Leserecht auf jeder Datei (Betriebsanleitung, „Rechte der Quellen“)."
        XCTAssertEqual(q["nicht_lesbar_text"] as? String, nichtLesbar)

        // Auf dem Bildschirm: Kopf der Quelle mit der Zahl, der Knopf, noch keine Zeilen
        var e = try await elemente()
        XCTAssertEqual(e.first { $0["id"] as? String == "links:\(id)" }?["text"] as? String, "4 Links, 2 nicht verfolgt")
        XCTAssertEqual(e.first { $0["id"] as? String == "quelle_links:\(id)" }?["text"] as? String, "Links anzeigen")
        XCTAssertNil(e.first { $0["id"] as? String == "link:\(id):1" })
        XCTAssertTrue(finde(app, "quelle_links:\(id)"), "Knopf Links anzeigen")
        let kopf = element(app, "quelle:\(id)")
        if kopf.exists { XCTAssertTrue(kopf.label.contains("4 Links, 2 nicht verfolgt"), kopf.label) }
        XCTAssertEqual(e.first { $0["id"] as? String == "nicht_lesbar:\(id)" }?["text"] as? String, nichtLesbar)
        if kopf.exists { XCTAssertTrue(kopf.label.contains("143 Dateien für den Server nicht lesbar"), kopf.label) }

        // Aufklappen wie ein Klick
        #if os(iOS)
        element(app, "quelle_links:\(id)").tap()
        #else
        try await steuerung("POST", "/ansicht", ["aktivieren": "quelle_links:\(id)"])
        #endif
        var offen = false
        for _ in 0..<20 where !offen {
            offen = try await quelle()["links_offen"] as? Bool == true
            if !offen { try await Task.sleep(for: .seconds(0.5)) }
        }
        XCTAssertTrue(offen, "links_offen nach dem Aufklappen")
        e = try await elemente()
        XCTAssertEqual(e.first { $0["id"] as? String == "quelle_links:\(id)" }?["text"] as? String, "Links ausblenden")
        let erste = try XCTUnwrap(e.first { $0["id"] as? String == "link:\(id):1" }, "Zeile des ersten Links")
        XCTAssertEqual(erste["text"] as? String, "serien-archiv → /media/raid2/serien-archiv")
        XCTAssertEqual(erste["details"] as? String, "Ordner · verfolgt")
        XCTAssertEqual(e.first { $0["id"] as? String == "link:\(id):3" }?["details"] as? String, "Ordner · nicht verfolgt: Ziel fehlt")
        XCTAssertTrue(finde(app, "link:\(id):3"), "Zeile des Links ohne Ziel auf dem Bildschirm")
        let zeile = element(app, "link:\(id):3").label
        XCTAssertTrue(zeile.contains("alt → ../platte-weg/alt") && zeile.contains("Ziel fehlt"), zeile)
        print("LINKS \(id): \(q["links_text"] ?? "") | \(zeile)")

        // Zuklappen ueber die Steuerung
        try await steuerung("POST", "/ansicht", ["aktivieren": "quelle_links:\(id)"])
        let zu = try await quelle()["links_offen"] as? Bool
        XCTAssertEqual(zu, false)
        let danach = try await elemente()
        XCTAssertNil(danach.first { $0["id"] as? String == "link:\(id):1" }, "Zeilen wieder weg")

        #if os(tvOS)
        // Fokuswunsch der Steuerung auf den Knopf: die Seite rollt hin, die Fokus-Engine steht danach dort (Befund 21:
        // ohne Rollen blieb der Fokus oben auf "Täglich sichern", obwohl ansicht_lesen den Knopf nannte)
        try await steuerung("POST", "/ansicht", ["fokus": "sicherung_taeglich"])
        try await steuerung("POST", "/ansicht", ["aktivieren": "quelle_links:\(id)"])
        try await steuerung("POST", "/ansicht", ["fokus": "quelle_links:\(id)"])
        // Das fokussierte Element ist auf tvOS der Knopf selbst, ohne Kennung (die traegt die Zeile): an der Beschriftung
        let fokusiert = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        var fokussiert = false
        for _ in 0..<10 where !fokussiert {
            fokussiert = fokusiert.exists && (fokusiert.label == "Links ausblenden" || fokusiert.label == "Hide links"
                                              || fokusiert.identifier == "quelle_links:\(id)")
            if !fokussiert { try await Task.sleep(for: .seconds(0.5)) }
        }
        print("LINKS Fokus: \(fokusiert.exists ? fokusiert.label : "-")")
        XCTAssertTrue(fokussiert, "Fokus-Engine steht auf Links ausblenden")
        XCTAssertTrue(element(app, "link:\(id):4").exists, "letzte Link-Zeile erzeugt (Seite gerollt)")
        try await steuerung("POST", "/ansicht", ["aktivieren": "quelle_links:\(id)"])
        #endif
    }
}

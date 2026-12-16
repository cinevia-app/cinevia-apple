import XCTest

/// Tolerante Suche des Servers (Server-Sitzung 30) in der Mediathek: Reihenfolge des Servers, `treffer_grund` dezent an der
/// Kachel, dieselben Felder in der Steuerung `suche`, leere Trefferliste mit Hinweis, beim Tippen hoechstens eine Anfrage
/// im Flug. Gegen jeden Server nur lesend (Pi: Lese-Token, ohne Erststart): das Suchwort kommt aus dem Katalog selbst
/// (ein Wort eines Originaltitels, das nicht im Titel steht), den erwarteten Grund nennt der Server.
///
///     TEST_RUNNER_FILMHORT_SERVER=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_TOKEN=demo xcodebuild test … -only-testing:…/SucheTests
@MainActor
final class SucheTests: XCTestCase {
    let port = 47_907
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    func steuerung(_ methode: String, _ pfad: String, _ koerper: [String: String]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 30)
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

    /// Kacheln laut Steuerung (`ansicht_lesen`): auf tvOS liegt das Raster unter Weiterschauen und Merkliste oft
    /// ausserhalb des Bildes, dort gibt es fuer XCUITest noch keine Kachel
    func kachelnDa(sekunden: Int = 40) async throws -> Bool {
        for _ in 0..<sekunden {
            if let a = try? await steuerung("GET", "/ansicht"),
               (a["elemente"] as? [[String: Any]] ?? []).contains(where: { e in
                   (e["id"] as? String).map { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") } ?? false }) { return true }
            try await Task.sleep(for: .seconds(1))
        }
        return false
    }

    func starte() async throws -> (XCUIApplication, ServerDaten) {
        let env = ProcessInfo.processInfo.environment
        guard let daten = ServerDaten.ausUmgebung else { throw XCTSkip("FILMHORT_SERVER und FILMHORT_TOKEN fehlen (TEST_RUNNER_…)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", daten.server, "-server-token", daten.token, "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token]
            + (env["FILMHORT_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        let kacheln = try await kachelnDa()
        XCTAssertTrue(kacheln, "Mediathek mit Kacheln")
        return (app, daten)
    }

    /// Kleinbuchstaben ohne Akzente, Woerter (wie die Normalform des Servers, ohne Artikel-Regel)
    static func woerter(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Ein Wort eines Originaltitels, das im Titel nicht vorkommt (mindestens fuenf Buchstaben)
    func suchwort(_ daten: ServerDaten) -> String? {
        for e in daten.eintraege("/titel?art=film&limit=500") {
            guard let o = e["originaltitel"] as? String, let t = e["titel"] as? String else { continue }
            let imTitel = Set(Self.woerter(t))
            // Kein Titelwort, das mit dem Wort anfaengt oder in dem es steckt (sonst traefe der Titel selbst)
            let passt: (String) -> Bool = { w in
                w.count >= 5 && w.allSatisfy(\.isLetter) && !imTitel.contains { $0.contains(w) || w.hasPrefix($0) }
            }
            if let w = Self.woerter(o).first(where: passt) { return w }
        }
        return nil
    }

    static func kodiert(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }

    func testTreffergrundUndLeereListe() async throws {
        let (app, daten) = try await starte()
        guard let wort = suchwort(daten) else { throw XCTSkip("Kein Film mit eigenem Originaltitel im Katalog") }
        let antwort = daten.eintraege("/titel?suche=\(Self.kodiert(wort))&limit=20")
        guard let erster = antwort.first, let id = erster["id"] as? String, let grund = erster["treffer_grund"] as? String else {
            throw XCTSkip("Server ohne treffer_grund (vor Server-Sitzung 30) oder kein Treffer fuer \(wort)")
        }
        print("SUCHE \(wort): \(antwort.count) Treffer, erster \(id) \(grund)")

        try await steuerung("POST", "/ansicht", ["bildschirm": "mediathek"])
        let a = try await steuerung("POST", "/ansicht", ["suche": wort])
        let kacheln = (a["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            .filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") }
        // Reihenfolge des Servers: der beste Treffer steht vorn (Filme; Folgen stehen gesammelt in ihrer Serie)
        if erster["serie"] == nil || erster["serie"] is NSNull {
            XCTAssertEqual(kacheln.first, "titel:\(id)", "erste Kachel wie beim Server: \(kacheln)")
        }
        // Grund an der Kachel (Treffer im Titel selbst brauchen keinen Hinweis)
        if !["titel", "titel_anfang", "titel_woerter", "titel_teilwort", "jahr"].contains(grund), erster["serie"] == nil || erster["serie"] is NSNull {
            XCTAssertTrue(element(app, "treffer_grund:\(grund):titel:\(id)").waitForExistence(timeout: 10),
                          "Hinweis treffer_grund:\(grund) an titel:\(id)")
        }
        // Steuerung `suche`: dieselben Felder
        let s = try await steuerung("GET", "/suche?text=\(Self.kodiert(wort))&grenze=20")
        let t = (s["treffer"] as? [[String: Any]] ?? []).first { $0["titel_id"] as? String == id }
        XCTAssertEqual(t?["treffer_grund"] as? String, grund, "suche liefert treffer_grund: \(String(describing: t))")

        // Leere Trefferliste mit Hinweis
        try await steuerung("POST", "/ansicht", ["suche": "qxzvjw"])
        XCTAssertTrue(element(app, "suche_leer").waitForExistence(timeout: 10), "Hinweis bei leerer Trefferliste")
        let d = try await steuerung("GET", "/diagnose")
        let z = d["suche"] as? [String: Any] ?? [:]
        print("SUCHE Zahlen: \(z)")
        XCTAssertEqual(z["hoechstens_im_flug"] as? Int, 1, "hoechstens eine Suchanfrage im Flug")
        try await steuerung("POST", "/ansicht", ["suche": ""])
    }

    #if os(iOS)
    /// Tippen wie ein Mensch: jede Taste aendert den Suchtext; 250 ms Verzoegerung und Abbruch alter Anfragen halten die
    /// Anfragen klein, nie zwei zugleich, und das Ergebnis passt zum letzten Text.
    func testTippenEineAnfrageImFlug() async throws {
        let (app, daten) = try await starte()
        guard let wort = suchwort(daten) else { throw XCTSkip("Kein Film mit eigenem Originaltitel im Katalog") }
        guard let erster = daten.eintraege("/titel?suche=\(Self.kodiert(wort))&limit=5").first, let id = erster["id"] as? String else {
            throw XCTSkip("kein Treffer fuer \(wort)")
        }
        let vorher = (try await steuerung("GET", "/diagnose"))["suche"] as? [String: Any] ?? [:]
        let feld = app.searchFields.firstMatch
        XCTAssertTrue(feld.waitForExistence(timeout: 10), "Suchfeld")
        feld.tap()
        for z in wort { feld.typeText(String(z)) }
        let kachel = element(app, "titel:\(id)")
        XCTAssertTrue(kachel.waitForExistence(timeout: 15), "Treffer \(id) fuer \(wort)")
        try await Task.sleep(for: .seconds(1))
        let z = (try await steuerung("GET", "/diagnose"))["suche"] as? [String: Any] ?? [:]
        // Weitere Seiten (Ende der Liste sichtbar; am Pi fallen viele Folgen zu wenigen Serien-Kacheln zusammen) sind
        // keine Anfrage je Taste
        let nachgeladen = (z["nachgeladen"] as? Int ?? 0) - (vorher["nachgeladen"] as? Int ?? 0)
        let anfragen = (z["anfragen"] as? Int ?? 0) - (vorher["anfragen"] as? Int ?? 0) - nachgeladen
        print("SUCHE getippt \(wort.count) Zeichen: \(anfragen) Anfragen, \(z)")
        XCTAssertEqual(z["hoechstens_im_flug"] as? Int, 1, "nie zwei Suchanfragen zugleich")
        XCTAssertLessThanOrEqual(anfragen, wort.count, "hoechstens eine Anfrage je Taste")
        XCTAssertEqual(z["letzter_text"] as? String, wort, "Ergebnis gehoert zum letzten Text")
    }
    #endif
}

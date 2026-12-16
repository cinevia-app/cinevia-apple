import XCTest

/// Untertitel erkennen (Server ad55d70, `untertitel_erkennen`). Seit Engine 30 gegen den Beispielserver des Server-Repos
/// (`mcp-beispielserver --demo … --umwandler-demo`, Submodul 539b00f): tit-2001 hat im Demo-Katalog die Bildspuren 3
/// (VobSub, ger) und 6 (PGS, eng) (`bilduntertitel`; 4 und 5 sind die Textspuren des Testmediums), ein simulierter Umwandler erkennt sie in knapp 4 s und legt die
/// Spur 10001 ab, mit den Codes des Servers.
/// - `testErkennenUndSpurwahl` (Demo-Server): Knopf je Bildspur mit der Eingabe der Plattform (Siri Remote bzw. Tippen);
///   ein zweites Anlegen ueber die Steuerung, solange der Auftrag offen ist, liefert denselben; Stand, kein zweiter Knopf;
///   fertig: "Erkannt … (Spur 10001)". Wiedergabe: 10001 in spuren_auflisten mit `erkannt` und "· erkannt", waehlbar,
///   HUD-Wert `untertitel_erkannt`; die Vorwahl Deutsch nimmt eine Textspur der Datei, nicht die erkannte.
/// - `testOhneTesseract` (zweiter Demo-Server mit `--umwandler-ohne-tesseract`): Hinweis mit dem naechsten Schritt,
///   der Auftrag wartet.
/// - `testFehlerUndTesseractKommtDazu` bleibt an `werkzeuge/bilder-quellen-attrappe.py`: der Beispielserver kann einen
///   Erkennen-Fehler (`untertitel_ungueltig`) nicht auf Zuruf erzeugen und tesseract nicht zur Laufzeit dazuschalten.
///   Unabhaengig von der Testreihenfolge (Engine 34): `starte(…, attrappe: true)` setzt die Attrappe zurueck (vergisst
///   ihre Erkennen-Auftraege, erkannten Spuren und Schalter), und die Attrappe reicht von `GET /auftraege` ihres Servers
///   keine Erkennen-Auftraege durch. Vorher schlug vor dem Demo-Server der fertige Auftrag fuer Spur 3 aus
///   `testErkennenUndSpurwahl` durch (kein Knopf fuer Spur 3, rot in den vollen Suiten). Die Attrappe darf deshalb vor
///   dem Demo-Server oder vor dem Server ohne tesseract stehen; der Test prueft den Ausgangszustand selbst.
///
///     werkzeuge/demo-server.sh --hintergrund                                       # 8799, mit --umwandler-demo
///     DEMO_OHNE_TESSERACT=1 DEMO_PORT=8786 werkzeuge/demo-server.sh --hintergrund   # 8786
///     werkzeuge/bilder-quellen-attrappe.py --port 8785 --ziel http://127.0.0.1:8799 &   # oder vor 8786
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_DEMO_OHNE_TESSERACT=http://127.0.0.1:8786 \
///     TEST_RUNNER_FILMHORT_BILDER=http://127.0.0.1:8785 xcodebuild test … -only-testing:Cinevia-tvOS-UITests/ErkennenTests
///
/// Der Demo-Server haelt erkannte Spuren im Speicher: vor einer Wiederholung frisch starten.
@MainActor
final class ErkennenTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47897
    let token = "t"
    let datei = "dat-2001"
    /// PGS-Spur im Demo-Katalog (4 und 5 sind die Textspuren des Testmediums); an der Attrappe ist es Spur 4
    let pgs = 6

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Anfrage an die Attrappe oder die Steuerung; liefert Status und JSON
    @discardableResult
    func anfrage(_ url: String, _ methode: String = "GET", _ koerper: [String: Any]? = nil, token: String? = nil) async throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: url)!, timeoutInterval: 30)
        r.httpMethod = methode
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let koerper {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
        }
        var letzter = ""
        for _ in 0..<20 {
            do {
                let (d, a) = try await URLSession.shared.data(for: r)
                return ((a as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:])
            } catch {
                letzter = "\(error)"
                try await Task.sleep(for: .seconds(1))  // Steuerung startet noch
            }
        }
        XCTFail("\(url) nicht erreichbar: \(letzter)")
        return (0, [:])
    }

    @discardableResult
    func steuerung(_ methode: String, _ pfad: String, _ koerper: [String: Any]? = nil, status soll: Int = 200) async throws -> [String: Any] {
        let (s, j) = try await anfrage("http://127.0.0.1:\(port)/api/v1\(pfad)", methode, koerper, token: token)
        XCTAssertEqual(s, soll, "\(methode) \(pfad): \(j)")
        return j
    }

    func starte(_ server: String, attrappe: Bool = false) async throws -> XCUIApplication {
        if attrappe { try await anfrage(server + "/attrappe/zuruecksetzen", "POST", ["schritt": 2]) }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token, "-diagnose"]
        app.launch()
        for _ in 0..<30 {
            let s = try await steuerung("GET", "/server")
            let l = (s["server"] as? [[String: Any]]) ?? []
            if l.contains(where: { $0["gekoppelt"] as? Bool == true }) || s["gekoppelt"] as? Bool == true { return app }
            try await Task.sleep(for: .seconds(1))
        }
        XCTFail("App nicht gekoppelt")
        return app
    }

    /// Elemente der Ansicht nach Kennung
    func elemente() async throws -> [String: [String: Any]] {
        let a = try await steuerung("GET", "/ansicht")
        var r: [String: [String: Any]] = [:]
        for e in (a["elemente"] as? [[String: Any]]) ?? [] { if let id = e["id"] as? String { r[id] = e } }
        return r
    }

    /// Wartet, bis die Ansicht ein Element mit dieser Kennung hat (und es die Bedingung erfuellt)
    func warte(auf id: String, sekunden: Int = 30, _ bedingung: @escaping ([String: Any]) -> Bool = { _ in true }) async throws -> [String: Any] {
        for _ in 0..<(sekunden * 2) {
            if let e = try await elemente()[id], bedingung(e) { return e }
            try await Task.sleep(for: .milliseconds(500))
        }
        let da = try await elemente().filter { $0.key.hasPrefix("erkennen") }.map { "\($0.key): \($0.value["details"] ?? "-")" }.sorted()
        XCTFail("\(id) nicht erschienen: \(da)")
        return [:]
    }

    /// Element suchen; auf dem iPhone unter dem Kopf der Seite (rollen), auf tvOS mit der Taste nach unten
    func finde(_ app: XCUIApplication, _ id: String, timeout: Double = 15) -> Bool {
        let e = element(app, id)
        if e.waitForExistence(timeout: timeout / 3) { return true }
        #if os(iOS)
        for _ in 0..<8 where !e.exists {
            app.swipeUp()
            if e.waitForExistence(timeout: 1.5) { return true }
        }
        #elseif os(tvOS)
        for _ in 0..<20 where !e.exists {
            XCUIRemote.shared.press(.down)
            if e.waitForExistence(timeout: 1) { return true }
        }
        #endif
        return e.waitForExistence(timeout: timeout / 3)
    }

    /// Knopf mit der Eingabe der Plattform druecken: Siri Remote (Fokus ueber die Steuerung, sonst nach unten), Tippen
    func druecke(_ app: XCUIApplication, _ id: String) async throws {
        XCTAssertTrue(finde(app, id), id)
        #if os(tvOS)
        var a = try await steuerung("POST", "/ansicht", ["fokus": id])
        for _ in 0..<25 where a["fokus"] as? String != id {
            XCUIRemote.shared.press(.down)
            try await Task.sleep(for: .milliseconds(400))
            a = try await steuerung("GET", "/ansicht")
        }
        XCTAssertEqual(a["fokus"] as? String, id, "Fokus")
        try await Task.sleep(for: .seconds(1))
        XCUIRemote.shared.press(.select)
        #else
        element(app, id).tap()
        #endif
    }

    func oeffneTitel(_ app: XCUIApplication) async throws {
        try await steuerung("POST", "/ansicht", ["titel_id": "tit-2001"])
        _ = try await warte(auf: "abspielen:\(datei)")
    }

    func testErkennenUndSpurwahl() async throws {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (demo-server.sh mit --umwandler-demo)") }
        let app = try await starte(demo)
        try await oeffneTitel(app)
        // Hintergrundbild des Beispielservers (demo-server.sh legt es mit demo-hintergrund.py an)
        let hintergrund = try await warte(auf: "hintergrund", sekunden: 15) { ($0["details"] as? String)?.hasPrefix("da") == true }
        XCTAssertTrue((hintergrund["details"] as? String)?.hasPrefix("da") == true, "Hintergrundbild: \(hintergrund)")
        // Je Bildspur ein Knopf, die Textspuren der Datei haben keinen
        let vorher = try await elemente()
        XCTAssertNil(vorher["erkennen_stand:\(datei):3"], "Spur 3 schon erkannt: Demo-Server vor dem Lauf frisch starten")
        XCTAssertNotNil(vorher["erkennen:\(datei):3"], "Knopf VobSub")
        XCTAssertNotNil(vorher["erkennen:\(datei):\(pgs)"], "Knopf PGS")
        XCTAssertEqual(vorher.keys.filter { $0.hasPrefix("erkennen:\(datei):") }.count, 2, "nur die Bildspuren")

        try await druecke(app, "erkennen:\(datei):3")
        // Sofort ein zweites Anlegen: der simulierte Umwandler braucht knapp 4 s, der Auftrag ist sicher noch offen,
        // also derselbe (200 statt 201 am Server)
        let zweiter = try await steuerung("POST", "/auftraege", ["art": "untertitel_erkennen", "datei_id": datei, "spur": 3])
        XCTAssertEqual(zweiter["spur"] as? Int, 3)
        let stand = try await warte(auf: "erkennen_stand:\(datei):3", sekunden: 15)
        let auftrag = ((stand["details"] as? String) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("auf-") }.map { String($0.split(separator: " ")[0]) }
        XCTAssertNotNil(auftrag, "Auftrag im Stand: \(stand)")
        XCTAssertEqual(zweiter["auftrag_id"] as? String, auftrag, "derselbe Auftrag")
        // Kein zweiter Knopf, solange er offen ist (ist er schon fertig, gibt es den Knopf ebenfalls nicht mehr)
        let offen = try await elemente()
        XCTAssertNil(offen["erkennen:\(datei):3"], "Knopf weg, solange der Auftrag offen ist")
        // Fertig: erkannte Spur 10001
        let fertig = try await warte(auf: "erkennen_stand:\(datei):3", sekunden: 40) { ($0["details"] as? String)?.contains("erkannt 10001") == true }
        XCTAssertTrue((fertig["details"] as? String)?.contains("ocr.vtt") == true, "\(fertig)")
        // Meldungscode des Beispielservers (539b00f): untertitel_erkannt, Text aus Meldungen.xcstrings
        XCTAssertTrue((fertig["details"] as? String)?.contains("untertitel_erkannt") == true, "Meldungscode: \(fertig)")
        XCTAssertTrue(finde(app, "erkennen_stand:\(datei):3"), "Stand auf dem Bildschirm")
        // Die PGS-Spur bietet weiter an (andere Sprache)
        let nachher = try await elemente()
        XCTAssertNotNil(nachher["erkennen:\(datei):\(pgs)"])

        // Wiedergabe: Spur 10001 erkannt; die Vorwahl Deutsch nimmt eine Textspur der Datei, nicht die erkannte
        try await steuerung("POST", "/wiedergabe", ["titel_id": "tit-2001"])
        var spuren: [[String: Any]] = []
        for _ in 0..<40 {
            spuren = (try await steuerung("GET", "/spuren")["spuren"] as? [[String: Any]]) ?? []
            if spuren.contains(where: { $0["nummer"] as? Int == 10001 }) { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let erkannt = try XCTUnwrap(spuren.first { $0["nummer"] as? Int == 10001 }, "Spur 10001: \(spuren)")
        XCTAssertEqual(erkannt["erkannt"] as? Bool, true)
        XCTAssertEqual(erkannt["quelle"] as? String, "datei")
        XCTAssertTrue((erkannt["details"] as? String)?.hasSuffix("· erkannt") == true, "\(erkannt)")
        XCTAssertEqual(spuren.first { $0["nummer"] as? Int == 10003 }?["erkannt"] as? Bool, nil, "Bildspur nicht erkannt")
        try await steuerung("POST", "/untertitel", ["sprache": "ger"])
        let nachSprache = (try await steuerung("GET", "/spuren"))["spuren"] as? [[String: Any]] ?? []
        XCTAssertNotEqual(nachSprache.first { $0["gewaehlt"] as? Bool == true && $0["art"] as? String == "untertitel" }?["nummer"] as? Int, 10001,
                          "nach Sprache nicht die erkannte")
        try await steuerung("POST", "/untertitel", ["spur": 10001])
        try await steuerung("PATCH", "/diagnose/anzeige", ["an": true])
        var hud: [String: Any] = [:]
        for _ in 0..<20 {
            hud = (try await steuerung("GET", "/diagnose")["hud"] as? [String: Any]) ?? [:]
            if hud["untertitel_erkannt"] != nil { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(hud["untertitel_erkannt"] as? Bool, true, "HUD: \(hud.keys.sorted())")
        // Die Spurliste nennt sie auf dem Bildschirm
        try await steuerung("POST", "/ansicht", ["aktivieren": "spuren"])
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'ocr.vtt'")).firstMatch.waitForExistence(timeout: 10),
                      "Spurliste")
    }

    func testOhneTesseract() async throws {
        guard let ohne = env["FILMHORT_DEMO_OHNE_TESSERACT"] else {
            throw XCTSkip("FILMHORT_DEMO_OHNE_TESSERACT fehlt (DEMO_OHNE_TESSERACT=1 DEMO_PORT=8786 demo-server.sh)")
        }
        let app = try await starte(ohne)
        try await oeffneTitel(app)
        // Ohne tesseract wartet ein Auftrag fuer immer; hat ein frueherer Lauf (andere Plattform) ihn angelegt, steht er
        // schon da und es gibt keinen Knopf: dann genuegt der Stand
        if try await elemente()["erkennen:\(datei):\(pgs)"] != nil {
            try await druecke(app, "erkennen:\(datei):\(pgs)")
        }
        let hinweis = try await warte(auf: "erkennen_hinweis:\(datei):\(pgs)", sekunden: 20)
        XCTAssertTrue((hinweis["text"] as? String)?.contains("tesseract") == true, "\(hinweis)")
        XCTAssertTrue(finde(app, "erkennen_hinweis:\(datei):\(pgs)"), "Hinweis auf dem Bildschirm")
        let wartet = try await elemente()["erkennen_stand:\(datei):\(pgs)"]
        XCTAssertTrue((wartet?["details"] as? String)?.contains("wartet") == true, "\(String(describing: wartet))")
    }

    /// An der Attrappe: Fehler auf Zuruf und tesseract, das zur Laufzeit dazukommt (kann der Beispielserver nicht)
    func testFehlerUndTesseractKommtDazu() async throws {
        guard let attrappe = env["FILMHORT_BILDER"] else { throw XCTSkip("FILMHORT_BILDER fehlt (bilder-quellen-attrappe.py)") }
        let app = try await starte(attrappe, attrappe: true)
        try await anfrage(attrappe + "/attrappe/ohne-tesseract", "POST", ["an": true])
        try await oeffneTitel(app)
        // Ausgangszustand: beide Bildspuren der Attrappe bieten Erkennen an, gleich was frueher im Lauf erkannt wurde
        let anfang = try await elemente()
        XCTAssertNotNil(anfang["erkennen:\(datei):3"], "Knopf Spur 3 (Attrappe zurueckgesetzt?): \(anfang.keys.filter { $0.hasPrefix("erkennen") }.sorted())")
        XCTAssertNotNil(anfang["erkennen:\(datei):4"], "Knopf Spur 4")
        try await druecke(app, "erkennen:\(datei):4")
        _ = try await warte(auf: "erkennen_hinweis:\(datei):4", sekunden: 20)

        // tesseract da, aber das Ergebnis ist ungueltig: Fehler mit Code, danach "erneut"
        try await anfrage(attrappe + "/attrappe/ohne-tesseract", "POST", ["an": false])
        try await anfrage(attrappe + "/attrappe/erkennen-fehler", "POST", ["an": true])
        try await steuerung("POST", "/ansicht", ["aktivieren": "erkennen:\(datei):3"])
        let fehler = try await warte(auf: "erkennen_stand:\(datei):3", sekunden: 40) { ($0["details"] as? String)?.contains("untertitel_ungueltig") == true }
        XCTAssertTrue((fehler["details"] as? String)?.contains("fehler") == true, "\(fehler)")
        XCTAssertTrue(finde(app, "erkennen_code:\(datei):3"), "Code auf dem Bildschirm")
        let erneut = try await elemente()
        XCTAssertNotNil(erneut["erkennen:\(datei):3"], "erneut erkennen")
        // Spur 4 laeuft jetzt (tesseract da) und wird fertig
        _ = try await warte(auf: "erkennen_stand:\(datei):4", sekunden: 40) { ($0["details"] as? String)?.contains("erkannt 1000") == true }
        let zuletzt = try await elemente()
        XCTAssertNil(zuletzt["erkennen_hinweis:\(datei):4"], "Hinweis weg")
    }
}

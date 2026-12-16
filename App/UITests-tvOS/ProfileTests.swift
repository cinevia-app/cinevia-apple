import XCTest

/// Profile gegen den Beispielserver (zwei Demo-Profile: Familie, Kinder bis FSK 12): Karte "Wer schaut?" beim Start mit
/// Fokus auf dem aktiven Profil, Wechsel mit der Fernbedienung (Mediathek zeigt danach weniger Titel, Top Shelf heisst
/// "Weiterschauen · Kinder", ein Titel ueber FSK 12 laesst sich nicht abspielen), Menue behaelt das Profil, Wechsel
/// zurueck ueber die Einstellungen. Am Ende ist wieder Familie aktiv (die Wahl gilt am Server fuer das Token).
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test … -only-testing:Cinevia-tvOS-UITests/ProfileTests
@MainActor
final class ProfileTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_903

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func fokus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let eigene = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return eigene.exists ? eigene.identifier : "(\(e.label))"
    }

    func anfrage(_ basis: String, _ pfad: String, token: String, methode: String = "GET", koerper: String? = nil) throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: basis + "/api/v1" + pfad)!, timeoutInterval: 15)
        r.httpMethod = methode
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let koerper { r.httpBody = Data(koerper.utf8); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        var daten: Data?
        var status = 0
        let fertig = expectation(description: pfad)
        URLSession.shared.dataTask(with: r) { d, a, _ in daten = d; status = (a as? HTTPURLResponse)?.statusCode ?? 0; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 20)
        return (status, daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
    }

    func app(_ pfad: String, methode: String = "GET", koerper: String? = nil) throws -> (Int, [String: Any]) {
        try anfrage("http://127.0.0.1:\(port)", pfad, token: "t", methode: methode, koerper: koerper)
    }

    func kacheln() throws -> Int {
        let e = try app("/ansicht").1["elemente"] as? [[String: Any]] ?? []
        return e.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("titel:") || $0.hasPrefix("serie:") }.count
    }

    func aktiv() throws -> String { try app("/profil").1["aktiv"] as? String ?? "-" }

    func testWerSchaut() throws {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (werkzeuge/demo-server.sh)") }
        // Ausgangslage am Server: Familie
        let (st, _) = try anfrage(demo, "/ich", token: "demo", methode: "PATCH", koerper: #"{"profil_id":"pro-1"}"#)
        XCTAssertEqual(st, 200, "Server zurueck auf Familie")
        let a = XCUIApplication()
        a.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                             "-steuerung-port", String(port), "-steuerung-token", "t", "-profilwahl", "an"]
        a.launch()
        XCTAssertTrue(element(a, "profilwahl").waitForExistence(timeout: 20), "Karte Wer schaut?")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(fokus(a), "profil:pro-1", "Fokus auf dem aktiven Profil")
        XCTAssertEqual(try app("/ansicht").1["bildschirm"] as? String, "profilwahl")

        // Menue: Karte zu, Familie bleibt
        remote.press(.menu)
        XCTAssertTrue(element(a, "profilwahl").waitForNonExistence(timeout: 5), "Menue schliesst die Karte")
        XCTAssertEqual(try aktiv(), "pro-1")
        Thread.sleep(forTimeInterval: 2)
        let familie = try kacheln()

        // Ueber die Einstellungen zur Karte, rechts auf Kinder, waehlen
        _ = try app("/ansicht", methode: "POST", koerper: #"{"bildschirm":"einstellungen"}"#)
        XCTAssertTrue(element(a, "profil_wechseln").waitForExistence(timeout: 5), "Einstellungen: Profil wechseln")
        XCTAssertTrue(element(a, "profil_aktiv").exists)
        _ = try app("/ansicht", methode: "POST", koerper: #"{"aktivieren":"profil_wechseln"}"#)
        XCTAssertTrue(element(a, "profilwahl").waitForExistence(timeout: 5), "Karte aus den Einstellungen")
        Thread.sleep(forTimeInterval: 1)
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(fokus(a), "profil:pro-2", "rechts: Kinder")
        remote.press(.select)
        XCTAssertTrue(element(a, "profilwahl").waitForNonExistence(timeout: 8), "Karte zu nach der Wahl")
        XCTAssertEqual(try aktiv(), "pro-2", "Kinder aktiv")
        Thread.sleep(forTimeInterval: 3)
        let kinder = try kacheln()
        print("PROFILE Kacheln Familie \(familie), Kinder \(kinder)")
        XCTAssertLessThan(kinder, familie, "Kinder sieht weniger Titel")
        XCTAssertGreaterThan(kinder, 0)
        let top = try app("/topshelf").1["ueberschrift"] as? String ?? ""
        print("PROFILE Top Shelf: \(top)")
        XCTAssertTrue(top.hasSuffix("Kinder"), "Top Shelf mit Profil: \(top)")
        let (sperre, fehler) = try app("/wiedergabe", methode: "POST", koerper: #"{"titel_id":"tit-2004"}"#)
        print("PROFILE tit-2004 als Kinder: \(sperre) \(fehler["code"] ?? "-")")
        XCTAssertEqual(sperre, 403)
        XCTAssertEqual(fehler["code"] as? String, "altersfreigabe")
        let freigabe = try app("/altersfreigabe").1
        XCTAssertEqual(freigabe["profil_fsk"] as? Int, 12)

        // Zurueck auf Familie ueber die Steuerung
        let (zurueck, p) = try app("/profil", methode: "PUT", koerper: #"{"profil_id":"pro-1"}"#)
        XCTAssertEqual(zurueck, 200)
        XCTAssertEqual(p["aktiv"] as? String, "pro-1")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(try kacheln(), familie, "Familie sieht wieder alles")
    }

    /// Profil mit PIN (legt der Test am Server an und loescht es wieder): die Karte fragt die PIN ab, falsche PIN 403
    /// pin_falsch vom Server, richtige wechselt
    func testProfilMitPin() throws {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (werkzeuge/demo-server.sh)") }
        _ = try anfrage(demo, "/ich", token: "demo", methode: "PATCH", koerper: #"{"profil_id":"pro-1"}"#)
        let (angelegt, neu) = try anfrage(demo, "/profile", token: "demo", methode: "POST",
                                          koerper: ##"{"name":"Eltern","farbe":"#AA3355","symbol":"herz","pin":"4711"}"##)
        XCTAssertEqual(angelegt, 201, "Pruefprofil angelegt")
        let id = try XCTUnwrap(neu["id"] as? String)
        defer { _ = try? anfrage(demo, "/ich", token: "demo", methode: "PATCH", koerper: #"{"profil_id":"pro-1"}"#)
                _ = try? anfrage(demo, "/profile/\(id)", token: "demo", methode: "DELETE") }
        let a = XCUIApplication()
        a.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                             "-steuerung-port", String(port), "-steuerung-token", "t", "-profilwahl", "an"]
        a.launch()
        XCTAssertTrue(element(a, "profilwahl").waitForExistence(timeout: 20), "Karte")
        XCTAssertTrue(element(a, "profil:\(id)").exists, "drittes Profil auf der Karte")
        Thread.sleep(forTimeInterval: 1)
        for _ in 0..<2 { remote.press(.right); Thread.sleep(forTimeInterval: 0.6) }
        XCTAssertEqual(fokus(a), "profil:\(id)")
        remote.press(.select)
        XCTAssertTrue(element(a, "profil_pin").waitForExistence(timeout: 5), "PIN-Feld")
        XCTAssertEqual(try aktiv(), "pro-1", "ohne PIN kein Wechsel")
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertFalse(element(a, "profil_pin").exists, "Menue schliesst nur das PIN-Feld")
        XCTAssertTrue(element(a, "profilwahl").exists)

        let (falsch, f) = try app("/profil", methode: "PUT", koerper: "{\"profil_id\":\"\(id)\",\"pin\":\"0000\"}")
        print("PROFILE falsche PIN: \(falsch) \(f["code"] ?? "-") \(f["detail"] ?? "")")
        XCTAssertEqual(falsch, 403)
        XCTAssertEqual(f["code"] as? String, "pin_falsch")
        let (richtig, r) = try app("/profil", methode: "PUT", koerper: "{\"profil_id\":\"\(id)\",\"pin\":\"4711\"}")
        XCTAssertEqual(richtig, 200)
        XCTAssertEqual(r["aktiv"] as? String, id)
        XCTAssertTrue(element(a, "profilwahl").waitForNonExistence(timeout: 5), "Karte zu nach dem Wechsel")
    }
}

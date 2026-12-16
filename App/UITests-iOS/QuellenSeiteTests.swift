import XCTest

/// Einstellungen > Server-Stand > Quellen mit Touch (Auftrag Engine 14, Schritt 4): Dateien der Quelle (`inhalt`, Filter,
/// Mehr) und "Jetzt einlesen" (Scan-Auftrag bis zum Ende verfolgt), wie in der Web-Verwaltung. Ueber die Steuerung startet
/// kein Scan (409 bestaetigung_noetig mit Vorschau). Zahlen ueber die Steuerung (quellen_lesen) und die Attrappe.
///
/// - `testEchterServer`: gegen einen lokal gebauten Server 0.2.0 (Submodul, "Ferienhaus (Test)" auf 8798, Quelle qu-filme
///   mit zwei Filmen und ihren Sidecars, Token mit pflegen/verwalten). Der Scan liest dieselben Dateien neu, aendert nichts.
/// - `testLaufenderScanUndMehr`: gegen die Attrappe (werkzeuge/bilder-quellen-attrappe.py): ein Scan laeuft schon, die App
///   bekommt 409 und verfolgt ihn; 51 Dateien in Seiten zu 50, drei verwaiste Sidecars.
///
/// - `testPruefsummenEchterServer`: gegen den lokalen Server 0.3.0: Jetzt einlesen mit Pruefsummen wartet ausserhalb
///   des Nachtfensters (Hinweis), Abbrechen (DELETE); ohne Nachtfenster SHA-256 in der Dateiliste. Setzt das Nachtfenster
///   kurz und schaltet es danach wieder aus; stempelt die Testfilme in FILMHORT_SERVER2_FILME neu (Zeit, nicht Inhalt).
///
/// - `testBefundeUndQuelleGesperrt`: gegen die Attrappe (Server 51709bd): Befunde der Quelle (Zaehler, vier Vorschlaege,
///   Kandidat, Text in der Sprache der App), `quelle_befunde_lesen`; Quelle hinzufuegen mit `/etc/filmhort` gibt die
///   Meldung `quelle_gesperrt`, ueber die Steuerung 409 bestaetigung_noetig.
///
/// Nie gegen den Pi (dort scannt der echte Server).
///
///     werkzeuge/demo-server.sh --hintergrund
///     werkzeuge/bilder-quellen-attrappe.py &
///     TEST_RUNNER_FILMHORT_SERVER2=http://127.0.0.1:8798 TEST_RUNNER_FILMHORT_SERVER2_TOKEN=<token> \
///       TEST_RUNNER_FILMHORT_SERVER2_FILME=$PWD/build/server2/filme \
///       TEST_RUNNER_FILMHORT_BILDER=http://127.0.0.1:8792 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS \
///       -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/QuellenSeiteTests
@MainActor
final class QuellenSeiteTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_895

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func anfrage(_ url: URL, methode: String = "GET", koerper: [String: Any]? = nil, token: String? = "t") throws -> (Int, [String: Any]) {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = methode
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let koerper {
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var daten: Data?
        var status = 0
        let fertig = expectation(description: url.path)
        URLSession.shared.dataTask(with: r) { d, a, _ in
            daten = d
            status = (a as? HTTPURLResponse)?.statusCode ?? 0
            fertig.fulfill()
        }.resume()
        wait(for: [fertig], timeout: 35)
        return (status, daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
    }

    func steuerung(_ pfad: String, _ koerper: [String: Any]? = nil) throws -> [String: Any] {
        try anfrage(URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, methode: koerper == nil ? "GET" : "POST", koerper: koerper).1
    }

    /// Eintrag der Quelle aus quellen_lesen
    func quelle(_ id: String) throws -> [String: Any] {
        let l = try steuerung("/server/quellen")["eintraege"] as? [[String: Any]] ?? []
        return try XCTUnwrap(l.first { $0["id"] as? String == id }, "Quelle \(id) in \(l.count) Eintraegen")
    }

    func dateien(_ id: String) throws -> [[String: Any]] {
        (try quelle(id)["dateien_liste"] as? [String: Any])?["eintraege"] as? [[String: Any]] ?? []
    }

    /// Bis das Element sichtbar und antippbar ist, nach oben wischen
    func tippe(_ app: XCUIApplication, _ id: String, tippen: Bool = true) {
        // Die Form ist eine Liste: Zeilen unterhalb des Sichtbaren gibt es erst nach dem Rollen
        let e = element(app, id)
        _ = e.waitForExistence(timeout: 5)
        // isHittable gilt schon, wenn das Element nur halb im Fenster liegt (Schalter Mit Pruefsummen bei y 940-992 im
        // Fenster bis 956, seit den Befunden): dann ginge der Tipp ueber den Rand. Ganz im Fenster, mit Abstand zur
        // Leiste unten und oben, zaehlt erst als sichtbar.
        let fenster = app.windows.firstMatch.frame
        func sichtbar() -> Bool {
            guard e.exists, e.isHittable else { return false }
            let f = e.frame
            return f.minY >= fenster.minY + 60 && f.maxY <= fenster.maxY - 90
        }
        var n = 0
        while !sichtbar(), n < 12, !(e.exists && e.frame.minY < fenster.minY + 60) { app.swipeUp(velocity: .slow); n += 1 }
        // ... oder es liegt oberhalb (nach "Mehr" steht der Filter weit oben)
        n = 0
        while !sichtbar(), n < 40 { app.swipeDown(velocity: .slow); n += 1 }
        XCTAssertTrue(sichtbar(), "\(id) antippbar: \(e.exists ? "\(e.frame)" : "fehlt") im Fenster \(fenster)")
        // Rollen ausklingen lassen, sonst trifft der Finger die Zeile daneben
        Thread.sleep(forTimeInterval: 0.8)
        if tippen { e.tap() }
    }

    /// Erste Zeile der Dateiliste: sie liegt unter "Inhalt" und entsteht erst beim Rollen (die Liste baut nur Sichtbares;
    /// seit dem Abschnitt Aktualisierung steht "Inhalt" oft am unteren Rand)
    func ersteDatei(_ app: XCUIApplication, _ q: String) -> Bool {
        let e = element(app, "datei:\(q):1")
        if e.waitForExistence(timeout: 5) { return true }
        for _ in 0..<6 {
            app.swipeUp(velocity: .slow)
            if e.waitForExistence(timeout: 2) { return true }
        }
        return e.waitForExistence(timeout: 5)
    }

    func starten(_ server: String, token: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", token, "-steuerung-port", String(port), "-steuerung-token", "t",
                               "-einrichtung-hinweise", "aus"]
        app.launch()
        var bildschirm = ""
        for _ in 0..<60 where bildschirm != "mediathek" {
            Thread.sleep(forTimeInterval: 0.5)
            bildschirm = (try? steuerung("/ansicht"))?["bildschirm"] as? String ?? ""
        }
        XCTAssertEqual(bildschirm, "mediathek")
        _ = try? steuerung("/ansicht", ["bildschirm": "server_stand"])
        return app
    }

    func warte(_ sekunden: Double, _ bedingung: () throws -> Bool) rethrows -> Bool {
        let ende = Date().addingTimeInterval(sekunden)
        while Date() < ende {
            if try bedingung() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return try bedingung()
    }

    func testEchterServer() throws {
        guard let s2 = env["FILMHORT_SERVER2"], let tok = env["FILMHORT_SERVER2_TOKEN"] else {
            throw XCTSkip("FILMHORT_SERVER2/FILMHORT_SERVER2_TOKEN fehlen (lokaler Server 0.2.0)")
        }
        let q = "qu-filme"
        let app = starten(s2, token: tok)

        // Dateien anzeigen: zwei Filme, zwei Sidecars, alle zugeordnet
        tippe(app, "quelle_inhalt:\(q)")
        XCTAssertTrue(ersteDatei(app, q), "erste Datei")
        var d = try dateien(q)
        XCTAssertEqual(d.count, 4, "\(d)")
        XCTAssertEqual(d.filter { $0["medienart"] as? String == "video" }.count, 2)
        XCTAssertTrue(d.filter { $0["medienart"] as? String == "video" }.allSatisfy { $0["sidecar"] as? String == "vorhanden" && $0["warnung"] as? Bool == false })
        XCTAssertFalse(element(app, "quelle_mehr:\(q)").exists, "eine Seite")

        // Filter: ohne Sidecar -> keine
        tippe(app, "quelle_filter:\(q)")
        XCTAssertTrue(element(app, "inhalt_leer:\(q)").waitForExistence(timeout: 15), "keine Dateien ohne Sidecar")
        let liste = try XCTUnwrap(try quelle(q)["dateien_liste"] as? [String: Any])
        XCTAssertEqual(liste["filter"] as? String, "ohne_sidecar")

        // Steuerung: nur Vorschau, kein Scan
        let (status, f) = try anfrage(URL(string: "http://127.0.0.1:\(port)/api/v1/ansicht")!, methode: "POST",
                                      koerper: ["aktivieren": "quelle_scannen:\(q)"])
        XCTAssertEqual(status, 409, "\(f)")
        XCTAssertEqual(f["code"] as? String, "bestaetigung_noetig", "\(f)")
        XCTAssertNil(try quelle(q)["scan"], "kein Scan ueber die Steuerung")

        // Jetzt einlesen mit dem Finger: Auftrag bis fertig verfolgt
        tippe(app, "quelle_scannen:\(q)")
        var scan: [String: Any] = [:]
        let fertig = try warte(60) {
            scan = try quelle(q)["scan"] as? [String: Any] ?? [:]
            return scan["status"] as? String == "fertig"
        }
        XCTAssertTrue(fertig, "\(scan)")
        XCTAssertTrue((scan["meldung_code"] as? String ?? "").hasPrefix("scan_fertig"), "\(scan)")
        XCTAssertTrue(element(app, "scan_stand:\(q)").exists, "Stand auf dem Bildschirm")
        // Nach dem Scan laedt die offene Liste neu (Filter bleibt)
        d = try dateien(q)
        XCTAssertEqual(d.count, 0)
    }

    /// Server-Einstellungen lesen oder aendern (Recht verwalten), gegen den lokalen Server 0.3.0
    func einstellungen(_ s2: String, _ tok: String, _ koerper: [String: Any]? = nil) throws -> [String: Any] {
        let (status, e) = try anfrage(URL(string: "\(s2)/api/v1/einstellungen")!, methode: koerper == nil ? "GET" : "PATCH",
                                      koerper: koerper, token: tok)
        XCTAssertEqual(status, 200, "einstellungen: \(e)")
        return e
    }

    /// Jetzt einlesen mit Pruefsummen (Server 0.3.0): ausserhalb des Nachtfensters wartet der Auftrag mit Hinweis und
    /// laesst sich abbrechen (DELETE); ohne Nachtfenster rechnet er SHA-256, die Dateiliste zeigt die Summe. Das
    /// Nachtfenster wird danach wieder ausgeschaltet (wie vorher: nicht gesetzt).
    func testPruefsummenEchterServer() throws {
        guard let s2 = env["FILMHORT_SERVER2"], let tok = env["FILMHORT_SERVER2_TOKEN"] else {
            throw XCTSkip("FILMHORT_SERVER2/FILMHORT_SERVER2_TOKEN fehlen (lokaler Server 0.3.0)")
        }
        let vorher = try einstellungen(s2, tok)
        guard vorher["umwandlung_nachtfenster"] == nil || vorher["umwandlung_nachtfenster"] is NSNull else {
            throw XCTSkip("Nachtfenster am Testserver schon gesetzt: \(vorher)")
        }
        // Ein Fenster, in dem jetzt nicht ist (drei bis vier Stunden spaeter, Ortszeit wie UTC)
        let f = DateFormatter()
        f.dateFormat = "HH:00"
        let fenster = f.string(from: Date().addingTimeInterval(3 * 3600)) + "-" + f.string(from: Date().addingTimeInterval(4 * 3600))
        // Aufraeumen auch nach einem Fehlschlag (continueAfterFailure = false beendet den Test ohne defer)
        addTeardownBlock { [self] in _ = try? einstellungen(s2, tok, ["umwandlung_nachtfenster": NSNull()]) }
        _ = try einstellungen(s2, tok, ["umwandlung_nachtfenster": fenster])

        // Der Server rechnet nur fehlende Summen; eine geaenderte Zeit der Datei verwirft die alte beim naechsten Scan.
        // Damit der Test wiederholbar ist, bekommen die Filme des Testservers die Zeit jetzt (Inhalt bleibt).
        var neuGestempelt = 0
        if let filme = env["FILMHORT_SERVER2_FILME"] {
            let fm = FileManager.default
            for n in (try? fm.subpathsOfDirectory(atPath: filme)) ?? [] where n.hasSuffix(".mkv") {
                try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: filme + "/" + n)
                neuGestempelt += 1
            }
        }
        let q = "qu-filme"
        let app = starten(s2, token: tok)
        print("PRUEFSUMMEN neu gestempelt: \(neuGestempelt)")
        // Ein Schalter in der Liste reagiert nur auf den Schalter selbst (rechts), nicht auf die Mitte der Zeile
        tippe(app, "quelle_pruefsummen:\(q)", tippen: false)
        element(app, "quelle_pruefsummen:\(q)").coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let sw = element(app, "quelle_pruefsummen:\(q)")
        XCTAssertTrue(try warte(5) { try quelle(q)["mit_pruefsummen"] as? Bool == true },
                      "Schalter Mit Pruefsummen an: \((try? quelle(q)) ?? [:]), Element \(sw.frame) Wert \(String(describing: sw.value)), Fenster \(app.windows.firstMatch.frame)")
        XCTAssertTrue(element(app, "pruefsummen_hinweis:\(q)").exists, "Hinweis zum Schalter")

        // Wartet auf das Nachtfenster, Hinweis auf dem Bildschirm; Abbrechen mit dem Finger
        tippe(app, "quelle_scannen:\(q)")
        var scan: [String: Any] = [:]
        if neuGestempelt == 0 {
            // Ohne neu gestempelte Filme gibt es (ab dem zweiten Lauf) nichts zu rechnen und also nichts zu warten
            let ende = try warte(60) { (try quelle(q)["scan"] as? [String: Any])?["status"] as? String == "fertig" }
            XCTAssertTrue(ende)
            throw XCTSkip("FILMHORT_SERVER2_FILME fehlt: Warten aufs Nachtfenster und Abbrechen nur beim ersten Lauf pruefbar")
        }
        let wartet = try warte(60) {
            scan = try quelle(q)["scan"] as? [String: Any] ?? [:]
            return scan["wartet_auf_nachtfenster"] as? Bool == true
        }
        XCTAssertTrue(wartet, "\(scan)")
        XCTAssertEqual(scan["meldung_code"] as? String, "scan_pruefsummen_wartet", "\(scan)")
        XCTAssertEqual(scan["pruefsummen"] as? Bool, true, "\(scan)")
        XCTAssertTrue(element(app, "scan_nachtfenster:\(q)").waitForExistence(timeout: 10), "Hinweis Nachtfenster")
        let hinweis = element(app, "scan_stand:\(q)").label
        XCTAssertTrue(hinweis.contains(fenster.prefix(5)), "Fenster im Hinweis: \(hinweis)")
        print("PRUEFSUMMEN wartet: \(hinweis)")
        tippe(app, "quelle_scan_abbrechen:\(q)")
        let ab = try warte(30) {
            scan = try quelle(q)["scan"] as? [String: Any] ?? [:]
            return scan["status"] as? String == "abgebrochen"
        }
        XCTAssertTrue(ab, "\(scan)")
        XCTAssertFalse(element(app, "quelle_scan_abbrechen:\(q)").exists, "kein Abbrechen nach dem Abbruch")

        // Ohne Nachtfenster: rechnet bis fertig, Fortschritt nach Bytes, Summe in der Dateiliste
        _ = try einstellungen(s2, tok, ["umwandlung_nachtfenster": NSNull()])
        tippe(app, "quelle_scannen:\(q)")
        var codes = Set<String>()
        let fertig = try warte(180) {
            scan = try quelle(q)["scan"] as? [String: Any] ?? [:]
            if let c = scan["meldung_code"] as? String { codes.insert(c) }
            return scan["status"] as? String == "fertig"
        }
        print("PRUEFSUMMEN Codes: \(codes.sorted()), Ende: \(scan)")
        XCTAssertTrue(fertig, "\(scan)")
        XCTAssertEqual(scan["meldung_code"] as? String, "scan_fertig_mit_pruefsummen", "\(scan)")
        tippe(app, "quelle_inhalt:\(q)")
        XCTAssertTrue(ersteDatei(app, q), "erste Datei")
        let videos = try dateien(q).filter { $0["medienart"] as? String == "video" }
        XCTAssertEqual(videos.count, 2, "\(videos)")
        XCTAssertTrue(videos.allSatisfy { ($0["sha256"] as? String)?.count == 64 }, "SHA-256 je Video: \(videos)")
        let mitSumme = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS 'SHA-256'", "datei:\(q):"))
        // Die Liste baut nur sichtbare Zeilen: mindestens eine mit Summe auf dem Bildschirm (beide prueft quellen_lesen)
        XCTAssertGreaterThanOrEqual(mitSumme.count, 1, "Summe in der Dateiliste auf dem Bildschirm")
    }

    func testBefundeUndQuelleGesperrt() throws {
        guard let attrappe = env["FILMHORT_BILDER"] else { throw XCTSkip("FILMHORT_BILDER fehlt (bilder-quellen-attrappe.py)") }
        let q = "qu-demo"
        _ = try anfrage(URL(string: attrappe + "/attrappe/zuruecksetzen")!, methode: "POST", koerper: [:], token: nil)
        let app = starten(attrappe, token: "demo")
        tippe(app, "quelle_befunde:\(q)")
        var b: [String: Any] = [:]
        XCTAssertTrue(try warte(15) {
            b = try quelle(q)["befunde"] as? [String: Any] ?? [:]
            return (b["befunde"] as? [[String: Any]])?.count == 4
        }, "\(b)")
        XCTAssertEqual(b["abbild_fehlt"] as? Int, 3)
        XCTAssertEqual(b["mit_kandidat"] as? Int, 2)
        XCTAssertEqual((b["vorschlaege"] as? [String: Int])?.count, 4, "\(b["vorschlaege"] ?? "")")
        let liste = b["befunde"] as? [[String: Any]] ?? []
        let verschieben = try XCTUnwrap(liste.first { $0["vorschlag"] as? String == "verschieben" })
        XCTAssertEqual((verschieben["kandidat"] as? [String: Any])?["passt"] as? String, "name_und_groesse")
        XCTAssertTrue((verschieben["vorschlag_anzeige"] as? String ?? "").contains("zurückverschieben"), "\(verschieben)")
        let neu = try XCTUnwrap(liste.first { $0["vorschlag"] as? String == "neu_rechnen" })
        XCTAssertTrue((neu["vorschlag_anzeige"] as? String ?? "").contains("passt nur nach Größe"), "\(neu)")
        tippe(app, "befund:\(q):4", tippen: false)
        // Der Zaehler steht ueber den Befunden; nach dem Hinrollen zu Befund 4 kann er ausserhalb liegen (Liste erzeugt ihn dann nicht)
        let zaehler = element(app, "befunde_zaehler:\(q)")
        for _ in 0..<4 where !zaehler.exists { app.swipeDown(); Thread.sleep(forTimeInterval: 0.6) }
        XCTAssertTrue(zaehler.exists, "Zaehler der Befunde")
        // Ueber die Steuerung dasselbe, nur lesen
        let w = try steuerung("/server/quellen/befunde?quelle=\(q)")
        XCTAssertEqual((w["befunde"] as? [[String: Any]])?.count, 4, "\(w)")
        XCTAssertEqual(try anfrage(URL(string: attrappe + "/attrappe/stand")!, token: nil).1["befunde"] as? Int, 2, "Finger und Steuerung")
        tippe(app, "quelle_befunde:\(q)")
        XCTAssertTrue(try warte(5) { try quelle(q)["befunde"] == nil }, "ausgeblendet")

        // Quelle hinzufuegen: Systemordner lehnt der Server ab, die Meldung kommt in der Sprache der App
        tippe(app, "quelle_neu_ordner")
        element(app, "quelle_neu_ordner").typeText("/etc/filmhort")
        tippe(app, "quelle_anlegen")
        let m = element(app, "quelle_anlegen_meldung")
        XCTAssertTrue(m.waitForExistence(timeout: 10))
        XCTAssertTrue(m.label.contains("/etc/filmhort kann keine Quelle sein"), m.label)
        let (status, f) = try anfrage(URL(string: "http://127.0.0.1:\(port)/api/v1/ansicht")!, methode: "POST",
                                      koerper: ["aktivieren": "quelle_anlegen"])
        XCTAssertEqual(status, 409, "\(f)")
        XCTAssertEqual(f["code"] as? String, "bestaetigung_noetig", "\(f)")
        XCTAssertEqual(try anfrage(URL(string: attrappe + "/attrappe/stand")!, token: nil).1["quelle_anlegen"] as? Int, 1,
                       "nur der Finger legt an")
    }

    func testLaufenderScanUndMehr() throws {
        guard let attrappe = env["FILMHORT_BILDER"] else { throw XCTSkip("FILMHORT_BILDER fehlt (bilder-quellen-attrappe.py)") }
        let q = "qu-demo"
        // Scan-Schritt 5 s: der laufende Scan dauert etwa 20 s, auch in einem langsamen Gesamtlauf genug zum Tippen
        _ = try anfrage(URL(string: attrappe + "/attrappe/zuruecksetzen")!, methode: "POST", koerper: ["schritt": 5], token: nil)
        defer { _ = try? anfrage(URL(string: attrappe + "/attrappe/zuruecksetzen")!, methode: "POST", koerper: [:], token: nil) }
        let app = starten(attrappe, token: "demo")
        tippe(app, "quelle_scannen:\(q)", tippen: false)
        // Ein Scan laeuft schon (wie aus der Web-Verwaltung angestossen)
        let (s, laufend) = try anfrage(URL(string: attrappe + "/api/v1/quellen/\(q)/scannen")!, methode: "POST", koerper: [:], token: "demo")
        XCTAssertEqual(s, 202, "\(laufend)")
        let laufendID = try XCTUnwrap(laufend["id"] as? String)
        tippe(app, "quelle_scannen:\(q)")
        var scan: [String: Any] = [:]
        XCTAssertTrue(try warte(10) {
            scan = try quelle(q)["scan"] as? [String: Any] ?? [:]
            return scan["auftrag_id"] as? String == laufendID
        }, "verfolgt den laufenden: \(scan)")
        XCTAssertTrue(try warte(60) {
            scan = try quelle(q)["scan"] as? [String: Any] ?? [:]
            return scan["status"] as? String == "fertig"
        }, "\(scan)")
        XCTAssertEqual(scan["meldung_code"] as? String, "scan_fertig")
        let stand = try anfrage(URL(string: attrappe + "/attrappe/stand")!, token: nil).1
        XCTAssertEqual(stand["scans"] as? Int, 1, "kein zweiter Scan: \(stand)")
        XCTAssertEqual(stand["scan_409"] as? Int, 1, "\(stand)")

        // 51 Dateien: 50, dann Mehr
        tippe(app, "quelle_inhalt:\(q)")
        XCTAssertTrue(ersteDatei(app, q), "erste Datei")
        XCTAssertEqual(try dateien(q).count, 50)
        tippe(app, "quelle_mehr:\(q)")
        XCTAssertTrue(try warte(15) { try dateien(q).count == 51 }, "nach Mehr")
        XCTAssertFalse(element(app, "quelle_mehr:\(q)").exists)

        // Filter zweimal: verwaiste Sidecars, mit Warnung
        tippe(app, "quelle_filter:\(q)")
        var liste: [String: Any] = [:]
        XCTAssertTrue(try warte(15) {
            liste = try quelle(q)["dateien_liste"] as? [String: Any] ?? [:]
            return liste["filter"] as? String == "ohne_sidecar"
        }, "\(liste["filter"] ?? "keine Liste")")
        tippe(app, "quelle_filter:\(q)")
        var d: [[String: Any]] = []
        XCTAssertTrue(try warte(15) {
            d = try dateien(q)
            return (try quelle(q)["dateien_liste"] as? [String: Any])?["filter"] as? String == "verwaist" && !d.isEmpty
        })
        XCTAssertEqual(d.count, 3, "\(d)")
        XCTAssertTrue(d.allSatisfy { $0["sidecar"] as? String == "verwaist" && $0["warnung"] as? Bool == true }, "\(d)")
        tippe(app, "datei:\(q):3", tippen: false)
        XCTAssertFalse(element(app, "datei:\(q):4").exists)
    }
}

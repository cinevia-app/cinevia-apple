import XCTest

/// Zuordnung pruefen und korrigieren (Auftrag Engine 32, Punkt 2): der Weg eines Kunden bei einer Fehlzuordnung am
/// Beispielserver (aendert dort, deshalb nur mit `FILMHORT_DEMO` gleich `FILMHORT_SERVER`; nie gegen den Pi).
///
/// - `testKandidatRueckgaengigBestaetigen` (tit-2006): Herkunft und Kandidaten mit Jahr und Uebereinstimmung, einen
///   anderen Kandidaten waehlen, Rueckgaengig, Bestaetigen. tvOS: der Fokus steht nach jeder Aktion auf dem naechsten
///   sinnvollen Knopf (Rueckgaengig bzw. Aendern), nicht irgendwo.
/// - `testKandidatenMitBildJahrUndGruenden` (tit-2006, Engine 34): am Server offen gesetzt; der Hinweis oben nennt den
///   besten Kandidaten mit Jahr und bestem Grund und fuehrt zur Liste (tvOS: Fokus auf dem ersten Kandidaten). Die Liste
///   zeigt Bild (ueber den Server, `<demo>/kandidaten/tmdb-99000006.png`), Jahr, Originaltitel, Quelle, Gruende; der
///   zweite Kandidat hat kein Bild (Platzhalter). VoiceOver liest Jahr und Grund.
/// - `testAendernAlsFolge` (tit-2008): Formular "Ändern …", erst ein falsches Jahr (Fehler im Formular, es bleibt offen),
///   dann Folge einer Serie mit Serie, Staffel, Folge; Hinweis auf den Abgleich, Rueckgaengig steht da.
/// - `testAnderesGeraet` (tit-2003): ein anderes Geraet setzt die Zuordnung am Server auf offen (`zuordnung.geaendert`):
///   die offene Seite zeigt es ohne Neustart, oben erscheint "Zuordnung prüfen" und fuehrt zur Zuordnung.
///
/// Navigiert wird zur Detailseite ueber die Steuerung (der Weg durch die Mediathek ist in anderen Tests); in der
/// Zuordnung bedient der Test wie ein Mensch: iOS tippt, tvOS drueckt die Fernbedienung, macOS klickt und tippt (Return
/// sendet, Esc bricht ab).
///
///     TEST_RUNNER_FILMHORT_SERVER=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_TOKEN=demo \
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test … -only-testing:<Ziel>/ZuordnungTests
@MainActor
final class ZuordnungTests: XCTestCase {
    let port = 47_908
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

    /// Wie ein anderes Geraet: PUT /titel/{id}/identitaet direkt am Demo-Server
    func amServer(_ daten: ServerDaten, _ titel: String, _ felder: [String: Any]) async throws -> Int {
        var r = URLRequest(url: URL(string: daten.server + "/api/v1/titel/\(titel)/identitaet")!, timeoutInterval: 15)
        r.httpMethod = "PUT"
        r.setValue("Bearer \(daten.token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: felder)
        let (_, a) = try await URLSession.shared.data(for: r)
        return (a as? HTTPURLResponse)?.statusCode ?? 0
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
        guard let daten = ServerDaten.ausUmgebung else { throw XCTSkip("FILMHORT_SERVER und FILMHORT_TOKEN fehlen (TEST_RUNNER_…)") }
        guard ServerDaten.gegenDemo else { throw XCTSkip("Schreibt am Server: nur gegen den Demo-Server (FILMHORT_DEMO)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", daten.server, "-server-token", daten.token, "-server-rechte", "lesen,abspielen,steuern,pflegen",
                               "-einrichtung-hinweise", "aus", "-steuerung-port", String(port), "-steuerung-token", token]
        app.launch()
        let kacheln = try await kachelnDa()
        XCTAssertTrue(kacheln, "Mediathek mit Kacheln")
        return (app, daten)
    }

    /// Detailseite oeffnen und warten, bis die Zuordnung mit Rechten da ist
    func oeffne(_ app: XCUIApplication, _ titel: String) async throws {
        try await steuerung("POST", "/ansicht", ["bildschirm": "mediathek"])
        try await steuerung("POST", "/ansicht", ["titel_id": titel])
        for _ in 0..<30 {
            let a = try await steuerung("GET", "/ansicht")
            let ids = (a["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            if ids.contains("zuordnung_aendern") { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("Zuordnung mit Recht pflegen auf \(titel)")
    }

    func ids(_ a: [String: Any]) -> [String] { (a["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }

    /// Zustand ueber die Steuerung (ansicht_lesen): Listenzeilen ausserhalb des Bildschirms gibt es fuer XCUITest nicht
    func steht(_ id: String, _ da: Bool = true, sekunden: Int = 15) async throws -> Bool {
        for _ in 0..<(sekunden * 2) {
            if ids(try await steuerung("GET", "/ansicht")).contains(id) == da { return true }
            try await Task.sleep(for: .milliseconds(500))
        }
        return false
    }

    /// Lage der Zuordnung fuer die Fehlersuche: Fokus laut Steuerung und laut System, die Elemente der Zuordnung mit
    /// `aktiv` und Details
    func lage(_ app: XCUIApplication) async throws -> String {
        let a = try await steuerung("GET", "/ansicht")
        let e = (a["elemente"] as? [[String: Any]] ?? []).filter { ($0["id"] as? String)?.hasPrefix("zuordnung") ?? false }
            .map { "\($0["id"] ?? "-") aktiv=\($0["aktiv"] ?? "-") \"\($0["text"] ?? "")\" \($0["details"] ?? "")" }
        #if os(tvOS)
        let system = fokus(app)
        #else
        let system = "-"
        #endif
        // Wo die Zeilen liegen (Punkte): eine Zeile ausserhalb des Bildes gibt es fuer das System nicht
        let rahmen = ["kandidat:0", "kandidat:1", "zuordnung_bestaetigen", "zuordnung_aendern", "zuordnung_rueckgaengig"].map { id -> String in
            let x = element(app, id)
            return x.exists ? "\(id) y \(Int(x.frame.minY))…\(Int(x.frame.maxY))" : "\(id) fehlt"
        }.joined(separator: ", ")
        return "rahmen \(rahmen) | fokus \(a["fokus"] ?? "-") system \(system) hinweis \(a["hinweis"] ?? "-") | " + e.joined(separator: " | ")
    }

    func text(_ id: String) async throws -> String {
        let a = try await steuerung("GET", "/ansicht")
        return (a["elemente"] as? [[String: Any]] ?? []).first { $0["id"] as? String == id }?["text"] as? String ?? ""
    }

    // MARK: Bedienen je Plattform

    #if os(tvOS)
    let remote = XCUIRemote.shared

    /// Kennung des fokussierten Elements (wie FokusTests)
    func fokus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let innen = e.descendants(matching: .any)
        let eigene = innen.matching(NSPredicate(format: "identifier CONTAINS ':' OR identifier BEGINSWITH 'zuordnung'")).firstMatch
        if eigene.exists { return eigene.identifier }
        let sonst = innen.matching(NSPredicate(format: "identifier != '' AND NOT identifier CONTAINS '.'")).firstMatch
        return sonst.exists ? sonst.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    /// Mit "runter" (bzw. "hoch") bis zum Element, hoechstens `max` Schritte; am Rand (Fokus bewegt sich nicht mehr)
    /// kehrt die Suche einmal um. Gibt die Zahl der Schritte
    @discardableResult
    func fokussiere(_ app: XCUIApplication, _ id: String, max: Int = 40, hoch: Bool = false) -> Int {
        var richtung = hoch
        var umgekehrt = false
        var vorher = ""
        for n in 0...max {
            let jetzt = fokus(app)
            // Segmente eines Pickers tragen keine eigene Kennung: Fokus im Inneren des Ziels zaehlt auch
            let innen = element(app, id).descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            if jetzt == id || (element(app, id).exists && innen.exists) { print("ZUORDNUNG Fokus \(id) nach \(n) Schritten"); return n }
            if n > 0, jetzt == vorher, !umgekehrt { richtung.toggle(); umgekehrt = true }
            vorher = jetzt
            remote.press(richtung ? .up : .down)
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("Fokus erreicht \(id) nicht (steht auf \(fokus(app)))")
        return -1
    }

    func bediene(_ app: XCUIApplication, _ id: String) {
        fokussiere(app, id)
        remote.press(.select)
    }

    /// Fokus wartet auf ein Element (nach einer Aktion setzt die App ihn selbst)
    func fokusWird(_ app: XCUIApplication, _ id: String, sekunden: Double = 8) -> Bool {
        let ende = Date().addingTimeInterval(sekunden)
        while Date() < ende {
            if fokus(app) == id { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        print("ZUORDNUNG Fokus steht auf \(fokus(app)), erwartet \(id)")
        return false
    }
    #else
    /// Bis zum Element rollen (iOS) und tippen bzw. klicken (macOS)
    func bediene(_ app: XCUIApplication, _ id: String) {
        let e = element(app, id)
        #if os(iOS)
        for _ in 0..<8 where !(e.exists && e.isHittable) { app.swipeUp() }
        for _ in 0..<12 where !(e.exists && e.isHittable) { app.swipeDown() }   // Ziel liegt oberhalb
        XCTAssertTrue(e.waitForExistence(timeout: 5) && e.isHittable, "\(id) erreichbar")
        e.tap()
        #else
        XCTAssertTrue(e.waitForExistence(timeout: 10), "\(id) da")
        e.click()
        #endif
    }
    #endif

    /// Text in ein Feld des Formulars (vorher leeren)
    func tippe(_ app: XCUIApplication, _ id: String, _ text: String) {
        let feld = element(app, id)
        XCTAssertTrue(feld.waitForExistence(timeout: 10), "Feld \(id)")
        #if os(tvOS)
        // Fernbedienung: Feld fokussieren, Klick oeffnet die Tastatur; typeText ersetzt nicht, also erst leeren
        fokussiere(app, id, hoch: false)
        remote.press(.select)
        Thread.sleep(forTimeInterval: 1)
        let alt = (feld.value as? String) ?? ""
        if !alt.isEmpty { app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: alt.count)) }
        if !text.isEmpty { app.typeText(text) }
        remote.press(.menu)  // Tastatur zu, zurueck ins Formular
        Thread.sleep(forTimeInterval: 1)
        #else
        #if os(iOS)
        feld.tap()
        #else
        feld.click()
        #endif
        let alt = (feld.value as? String) ?? ""
        if !alt.isEmpty, alt != feld.placeholderValue {
            feld.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: alt.count + 2))
        }
        if !text.isEmpty { feld.typeText(text) }
        #endif
    }

    // MARK: Tests

    func testKandidatRueckgaengigBestaetigen() async throws {
        let (app, daten) = try await starte()
        // Stand wie im Katalog: MediathekTests bestaetigt tit-2006 in derselben Suite, ein bestaetigter Titel hat am
        // Beispielserver keine Kandidaten mehr
        let zurueckgesetzt = try await amServer(daten, "tit-2006", ["status": "vorschlag", "tmdb_id": NSNull(), "gesperrt": false])
        XCTAssertEqual(zurueckgesetzt, 200, "tit-2006 am Demo-Server auf Vorschlag")
        try await oeffne(app, "tit-2006")
        let a = try await steuerung("GET", "/ansicht")
        XCTAssertTrue(ids(a).contains("zuordnung_herkunft"), "Herkunft genannt: \(ids(a))")
        XCTAssertTrue(ids(a).contains("kandidat:1"), "zwei Kandidaten: \(ids(a))")

        // Anderen Kandidaten waehlen (Der Kupfergarten, 2009)
        bediene(app, "kandidat:1")
        let rueck = try await steht("zuordnung_rueckgaengig")
        XCTAssertTrue(rueck, "Rueckgaengig nach dem Kandidaten")
        #if os(tvOS)
        let fokusDa = fokusWird(app, "zuordnung_rueckgaengig")
        if !fokusDa { print("ZUORDNUNG Fokus nicht auf Rueckgaengig: \(try await lage(app))") }
        XCTAssertTrue(fokusDa, "Fokus nach dem Kandidaten auf Rueckgaengig")
        #endif
        let status = try await text("zuordnung")
        XCTAssertTrue(status.contains("TMDB 99000106"), "Kandidat am Server: \(status)")

        // Rueckgaengig
        bediene(app, "zuordnung_rueckgaengig")
        let weg = try await steht("zuordnung_rueckgaengig", false)
        if !weg { print("ZUORDNUNG Rueckgaengig steht noch: \(try await lage(app))") }
        XCTAssertTrue(weg, "Rueckgaengig erledigt")
        #if os(tvOS)
        XCTAssertTrue(fokusWird(app, "zuordnung_aendern"), "Fokus nach Rueckgaengig auf Aendern")
        #endif
        let zurueck = try await text("zuordnung")
        XCTAssertFalse(zurueck.contains("99000106"), "Kennung zurueckgenommen: \(zurueck)")

        // Bestaetigen
        #if os(tvOS)
        fokussiere(app, "zuordnung_bestaetigen", hoch: true)
        remote.press(.select)
        #else
        bediene(app, "zuordnung_bestaetigen")
        #endif
        let bestaetigt = try await steht("zuordnung_bestaetigen", false)
        let nach = try await text("zuordnung")
        XCTAssertTrue(bestaetigt && nach.lowercased().contains("bestätigt"), "bestaetigt: \(nach)")
        #if os(tvOS)
        XCTAssertTrue(fokusWird(app, "zuordnung_rueckgaengig"), "Fokus nach dem Bestaetigen auf Rueckgaengig")
        #endif
    }

    /// Felder eines Elements der Ansicht (Steuerung)
    func steuerElement(_ id: String) async throws -> [String: Any] {
        let a = try await steuerung("GET", "/ansicht")
        return (a["elemente"] as? [[String: Any]] ?? []).first { $0["id"] as? String == id } ?? [:]
    }

    /// Wartet, bis die Details eines Elements den Text enthalten
    func details(_ id: String, enthalten teil: String, sekunden: Int = 20) async throws -> String {
        var d = ""
        for _ in 0..<(sekunden * 2) {
            d = try await steuerElement(id)["details"] as? String ?? ""
            if d.contains(teil) { return d }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("\(id): \(teil) fehlt in \(d)")
        return d
    }

    func testKandidatenMitBildJahrUndGruenden() async throws {
        let (app, daten) = try await starte()
        let offen = try await amServer(daten, "tit-2006", ["status": "offen", "tmdb_id": NSNull(), "gesperrt": false])
        XCTAssertEqual(offen, 200, "tit-2006 am Demo-Server offen")
        try await oeffne(app, "tit-2006")

        // Hinweis oben: Zweifel und der beste Kandidat mit Jahr und bestem Grund (ohne Gegen-Grund: der erste)
        var hinweis = ""
        for _ in 0..<30 {
            hinweis = try await text("zuordnung_hinweis")
            if hinweis.contains("Kupfergarten (2022)") { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertTrue(hinweis.contains("Kupfergarten (2022)"), "bester Kandidat im Hinweis: \(hinweis)")
        let k0 = try await steuerElement("kandidat:0")["details"] as? String ?? ""
        let ersterGrund = k0.components(separatedBy: "grund_text ").dropFirst().first?.components(separatedBy: " | ").first ?? "?"
        XCTAssertTrue(hinweis.contains(ersterGrund), "bester Grund \(ersterGrund) im Hinweis: \(hinweis)")
        let oben = element(app, "zuordnung_hinweis")
        XCTAssertTrue(oben.waitForExistence(timeout: 10), "Hinweis auf dem Bildschirm")

        // Ueber den Hinweis zur Liste: wie ein Kunde (Fernbedienung bzw. Tippen); die Zeilen erscheinen, die Bilder laden
        #if os(tvOS)
        fokussiere(app, "zuordnung_hinweis", hoch: true)
        remote.press(.select)
        XCTAssertTrue(fokusWird(app, "kandidat:0"), "Fokus nach dem Hinweis auf dem ersten Kandidaten")
        #else
        bediene(app, "zuordnung_hinweis")
        #endif

        // Erster Kandidat: Bild ueber den Server, Jahr, Originaltitel, Quelle, Gruende als Codes
        let d0 = try await details("kandidat:0", enthalten: "bild da (")
        for teil in ["jahr 2022", "originaltitel The Copper Garden", "quelle tmdb", "/api/v1/titel/tit-2006/kandidaten/tmdb-99000006/bild",
                     "gruende kandidat_titel_gleich,kandidat_jahr_gleich,kandidat_laufzeit_passt,kandidat_tmdb_kennung", "94 %"] {
            XCTAssertTrue(d0.contains(teil), "kandidat:0 \(teil): \(d0)")
        }
        // Zweiter: kein Bild am Server (Platzhalter), Gegen-Gruende
        let d1 = try await steuerElement("kandidat:1")["details"] as? String ?? ""
        for teil in ["bild ohne", "jahr 2009", "kandidat_jahr_anders", "kandidat_laufzeit_anders"] {
            XCTAssertTrue(d1.contains(teil), "kandidat:1 \(teil): \(d1)")
        }
        // Meldungen uebersetzt: kein Code im Text, Jahr eingesetzt
        let grundText = d1.components(separatedBy: "grund_text ").dropFirst().first ?? ""
        XCTAssertTrue(grundText.contains("2009") && grundText.contains("2022") && !grundText.contains("kandidat_"), "Gruende: \(grundText)")

        // VoiceOver: das Element auf dem Bildschirm liest Titel, Jahr, Originaltitel und den Grund
        let zeile = element(app, "kandidat:0")
        XCTAssertTrue(zeile.waitForExistence(timeout: 10), "Kandidat auf dem Bildschirm")
        let label = zeile.label
        XCTAssertTrue(label.contains("2022") && label.contains("The Copper Garden") && label.contains(ersterGrund),
                      "VoiceOver: \(label)")
        let zweite = element(app, "kandidat:1")
        if zweite.exists { XCTAssertTrue(zweite.label.contains("2009"), "VoiceOver kandidat:1: \(zweite.label)") }
        // Stand wie im Katalog fuer spaetere Tests
        let zurueck = try await amServer(daten, "tit-2006", ["status": "vorschlag", "tmdb_id": NSNull(), "gesperrt": false])
        XCTAssertEqual(zurueck, 200)
    }

    func testAendernAlsFolge() async throws {
        let (app, _) = try await starte()
        try await oeffne(app, "tit-2008")
        bediene(app, "zuordnung_aendern")
        XCTAssertTrue(element(app, "zuordnung_feld_titel").waitForExistence(timeout: 10), "Formular offen")

        // Falsches Jahr: Fehler im Formular, es bleibt offen
        tippe(app, "zuordnung_feld_jahr", "20x")
        bediene(app, "zuordnung_senden")
        XCTAssertTrue(element(app, "zuordnung_fehler").waitForExistence(timeout: 10), "Fehler bei falschem Jahr")
        XCTAssertTrue(element(app, "zuordnung_feld_titel").exists, "Formular bleibt offen")

        // Folge einer Serie
        tippe(app, "zuordnung_feld_jahr", "")
        tippe(app, "zuordnung_feld_titel", "Leuchtfeuer")
        #if os(tvOS)
        fokussiere(app, "zuordnung_feld_art", hoch: true)
        remote.press(.right)
        try await Task.sleep(for: .milliseconds(500))
        remote.press(.select)
        #else
        let folge = element(app, "zuordnung_feld_art").buttons.element(boundBy: 1)
        if folge.exists {
            #if os(iOS)
            folge.tap()
            #else
            folge.click()
            #endif
        }
        #endif
        XCTAssertTrue(element(app, "zuordnung_feld_serie").waitForExistence(timeout: 10), "Felder fuer die Folge")
        tippe(app, "zuordnung_feld_serie", "Hafenamt Lindholm")
        tippe(app, "zuordnung_feld_staffel", "3")
        tippe(app, "zuordnung_feld_folge", "1")
        #if os(macOS)
        app.typeKey(.return, modifierFlags: [])
        #else
        bediene(app, "zuordnung_senden")
        #endif
        for _ in 0..<30 where element(app, "zuordnung_feld_titel").exists { try await Task.sleep(for: .milliseconds(500)) }
        XCTAssertFalse(element(app, "zuordnung_feld_titel").exists, "Formular zu")
        let a = try await steuerung("GET", "/ansicht")
        XCTAssertTrue(ids(a).contains("zuordnung_rueckgaengig") && ids(a).contains("zuordnung_abgleich"),
                      "Rueckgaengig und Hinweis auf den Abgleich: \(ids(a))")
        let z = try await steuerung("GET", "/suche?text=Leuchtfeuer&grenze=5")
        print("ZUORDNUNG Suche Leuchtfeuer: \(z)")
        XCTAssertTrue("\(z)".contains("tit-2008"), "Suche findet die Folge: \(z)")
    }

    func testAnderesGeraet() async throws {
        let (app, daten) = try await starte()
        // Stand wie im Katalog (bestaetigt), auch nach einem frueheren Lauf am selben Server; der Beispielserver
        // bestaetigt einen offenen Titel nicht direkt, darum ueber Vorschlag; ohne Sperre, sonst 409 beim Setzen auf offen
        for status in ["vorschlag", "bestaetigt"] {
            let r = try await amServer(daten, "tit-2003", ["status": status, "gesperrt": false])
            XCTAssertEqual(r, 200, "tit-2003 am Demo-Server auf \(status)")
        }
        try await oeffne(app, "tit-2003")
        XCTAssertFalse(element(app, "zuordnung_hinweis").exists, "bestaetigt: kein Hinweis oben")
        // Ein anderes Geraet setzt die Zuordnung auf offen; die Seite ist offen und laedt nicht neu von selbst
        let st = try await amServer(daten, "tit-2003", ["status": "offen"])
        XCTAssertEqual(st, 200, "PUT am Demo-Server")
        XCTAssertTrue(element(app, "zuordnung_hinweis").waitForExistence(timeout: 15), "Hinweis oben ohne Neustart (zuordnung.geaendert)")
        let d = try await steuerung("GET", "/diagnose")
        print("ZUORDNUNG Nachzug: \(d["zuordnung"] ?? "-")")
        XCTAssertGreaterThanOrEqual((d["zuordnung"] as? [String: Any])?["ereignisse"] as? Int ?? 0, 1, "Ereignis angekommen")
        #if os(tvOS)
        // Hinweis liegt oben: hoch bis dorthin, Klick fuehrt zur Zuordnung (ohne Kandidaten: Aendern)
        fokussiere(app, "zuordnung_hinweis", hoch: true)
        remote.press(.select)
        XCTAssertTrue(fokusWird(app, "zuordnung_aendern"), "Fokus springt zu Aendern")
        #else
        bediene(app, "zuordnung_hinweis")
        let ziel = element(app, "zuordnung_aendern")
        for _ in 0..<15 where !(ziel.exists && ziel.isHittable) { try await Task.sleep(for: .milliseconds(300)) }
        XCTAssertTrue(ziel.exists && ziel.isHittable, "Seite rollt zu Aendern")
        bediene(app, "zuordnung_aendern")
        XCTAssertTrue(element(app, "zuordnung_feld_titel").waitForExistence(timeout: 10), "Formular aus dem Hinweis heraus")
        #if os(macOS)
        app.typeKey(.escape, modifierFlags: [])
        #else
        bediene(app, "zuordnung_abbrechen")
        #endif
        XCTAssertTrue(element(app, "zuordnung_feld_titel").waitForNonExistence(timeout: 10), "Abbrechen schliesst das Formular")
        #endif
    }
}

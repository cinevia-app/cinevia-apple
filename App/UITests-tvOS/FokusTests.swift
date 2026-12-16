import XCTest

/// Fokusfuehrung mit der Siri Remote im tvOS-Simulator: Tasten ueber `XCUIRemote`, Fokus als Kennung
/// (`accessibilityIdentifier`, dieselbe wie in `ansicht_lesen`). Braucht einen Server; Adresse und Token kommen aus
/// der Umgebung des Testlaufs (xcodebuild reicht `TEST_RUNNER_<NAME>` als `<NAME>` durch):
///
///     TEST_RUNNER_FILMHORT_SERVER=https://pi:48443 TEST_RUNNER_FILMHORT_TOKEN=… TEST_RUNNER_FILMHORT_PIN=… \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS -destination 'platform=tvOS Simulator,name=…'
///
/// Ohne diese Angaben werden die Tests uebersprungen. Der Erststart-Test braucht keinen Token, schickt aber eine
/// Kopplungsanfrage an den per Bonjour gefundenen Test-Server (gleicher Port wie FILMHORT_SERVER) (verfaellt dort nach 5 Minuten).
@MainActor
final class FokusTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// Kennung des fokussierten Elements ("" wenn keins)
    func fokus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        // Listenzeile auf tvOS: die Zelle hat den Fokus, die Kennung steht am Knopf darin
        // Kennungen der App haben einen Doppelpunkt (titel:, folge:, naechste: …); Symbolbilder tragen ihren Namen
        // ("checkmark.circle", "film") und zaehlen nur, wenn sonst nichts da ist
        let innen = e.descendants(matching: .any)
        let eigene = innen.matching(NSPredicate(format: "identifier CONTAINS ':'")).firstMatch
        if eigene.exists { return eigene.identifier }
        let sonst = innen.matching(NSPredicate(format: "identifier != '' AND NOT identifier CONTAINS '.'")).firstMatch
        return sonst.exists ? sonst.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    @discardableResult
    func druecke(_ app: XCUIApplication, _ taste: XCUIRemote.Button, _ n: Int = 1) -> String {
        for _ in 0..<n {
            remote.press(taste)
            Thread.sleep(forTimeInterval: 0.6)
        }
        let f = fokus(app)
        print("FOKUS nach \(Self.name(taste)): \(f)")
        return f
    }

    static func name(_ t: XCUIRemote.Button) -> String {
        switch t {
        case .up: "hoch"
        case .down: "runter"
        case .left: "links"
        case .right: "rechts"
        case .select: "ok"
        case .menu: "menu"
        default: "\(t.rawValue)"
        }
    }

    func mitServer(startseite: String = "start") throws -> XCUIApplication {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["FILMHORT_SERVER"], let token = env["FILMHORT_TOKEN"] else {
            throw XCTSkip("FILMHORT_SERVER und FILMHORT_TOKEN fehlen (TEST_RUNNER_…)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", startseite, "-server", server, "-server-token", token, "-einrichtung-hinweise", "aus"] + (env["FILMHORT_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        return app
    }

    /// Mediathek: Weiterschauen, Raster, Detailseite, zurueck auf dieselbe Kachel.
    func testMediathekMitFernbedienung() throws {
        let app = try mitServer()
        let titel = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'")).firstMatch
        XCTAssertTrue(titel.waitForExistence(timeout: 30), "Mediathek mit Kacheln erscheint (Erststart, gekoppelt)")
        let weiter = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'weiterschauen:'"))
        let mitWeiter = weiter.firstMatch.waitForExistence(timeout: 10)
        print("FOKUS Start: \(fokus(app)), Weiterschauen \(weiter.count)")

        // Startfokus: erste Kachel (Weiterschauen bzw. Raster)
        Thread.sleep(forTimeInterval: 1.5)
        var f = fokus(app)
        print("FOKUS Start nach Laden: \(f)")
        // Startseite (Engine 51): Fokus auf Abspielen im Kopf, darunter Weiterschauen, Zuletzt hinzugefuegt, Filme
        XCTAssertEqual(f, "start_abspielen", "Startfokus auf Abspielen im Kopf")
        for _ in 0..<3 where !(f.hasPrefix("weiterschauen:") || f.hasPrefix("titel:")) { f = druecke(app, .down) }
        if mitWeiter {
            XCTAssertTrue(f.hasPrefix("weiterschauen:"), "erste Reihe ist Weiterschauen: \(f)")
            if weiter.count > 1 {
                let neben = druecke(app, .right)
                XCTAssertTrue(neben.hasPrefix("weiterschauen:") && neben != f, "rechts in der Reihe: \(neben)")
            }
            f = druecke(app, .down)
        }
        for _ in 0..<4 where !(f.hasPrefix("titel:") || f.hasPrefix("serie:")) { f = druecke(app, .down) }
        XCTAssertTrue(f.hasPrefix("titel:") || f.hasPrefix("serie:"), "Reihe Filme: \(f)")
        // Im Raster stehen Filme und Serien nach Name gemischt (GET /serien): beides zaehlt
        func imRaster(_ k: String) -> Bool { k.hasPrefix("titel:") || k.hasPrefix("serie:") }
        let a = druecke(app, .right), b = druecke(app, .right)
        XCTAssertTrue(imRaster(a) && imRaster(b) && a != f && b != a, "rechts im Raster: \(f) \(a) \(b)")
        // Darunter die Reihe Serien (kurz: auch "Alle Serien" am Ende), hoch wieder in die Reihe Filme
        let unten = druecke(app, .down)
        XCTAssertTrue((imRaster(unten) || unten.hasPrefix("start_alle_")) && unten != b, "naechste Reihe: \(unten)")
        let hoch = druecke(app, .up)
        XCTAssertTrue(hoch.hasPrefix("titel:"), "zurueck nach oben in die Reihe Filme: \(hoch)")

        // Detailseite: Fokus auf Weiterschauen oder Abspielen
        druecke(app, .select)
        let knopf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'abspielen:' OR identifier BEGINSWITH 'weiter:'")).firstMatch
        XCTAssertTrue(knopf.waitForExistence(timeout: 20), "Detailseite mit Abspielen")
        Thread.sleep(forTimeInterval: 1)
        let d = fokus(app)
        print("FOKUS Detail: \(d)")
        XCTAssertTrue(d.hasPrefix("abspielen:") || d.hasPrefix("weiter:"), "Fokus auf der Detailseite: \(d)")
        let spuren = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'spur:'")).count
        print("DETAIL Texte mit Spuren: \(spuren)")

        // Menu: zurueck in die Mediathek, Fokus wieder auf der Kachel
        let zurueck = druecke(app, .menu)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(fokus(app), hoch, "nach Menu wieder auf der Kachel: \(zurueck)")
    }

    /// Weiterschauen fuehrt auf die Detailseite mit dem Fokus auf "Weiterschauen ab …".
    func testWeiterschauenFokussiertWeiter() throws {
        let app = try mitServer()
        let w = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'weiterschauen:'")).firstMatch
        guard w.waitForExistence(timeout: 30) else { throw XCTSkip("Server hat nichts zum Weiterschauen") }
        var f = fokus(app)
        for _ in 0..<3 where !f.hasPrefix("weiterschauen:") { f = druecke(app, .down) }
        XCTAssertTrue(f.hasPrefix("weiterschauen:"), "\(f)")
        // Eine Kachel mit Stand ("noch …" bzw. "S01E01 · bei …"); "weiter mit SxxEyy" ist eine Folge ohne Stand.
        // Auf tvOS nicht abspielbare Fassungen (DVD, MPEG-2) haben einen gesperrten Weiterschauen-Knopf, der keinen Fokus
        // nimmt; dann zurueck und die naechste Kachel.
        var geprueft = false
        for _ in 0..<6 {
            let wert = app.buttons[f].value as? String ?? ""
            print("WEITERSCHAUEN \(f): \(wert)")
            // "weiter mit S01E02" (in jeder Sprache: endet mit der Folge, ohne Zeit) ist eine Folge ohne Stand
            if wert.range(of: #"S\d+E\d+$"#, options: .regularExpression) != nil { f = druecke(app, .right); continue }
            druecke(app, .select)
            let knopf = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'weiter:'")).firstMatch
            // DVD ohne Fassung umgewandelt (Stand lag auf einer inzwischen geloeschten Umwandlung): Karte statt Knopf
            let karte = app.descendants(matching: .any)["umwandeln"]
            let bis = Date().addingTimeInterval(20)
            while !knopf.exists, !karte.exists, Date() < bis { Thread.sleep(forTimeInterval: 0.5) }
            if !knopf.exists, karte.exists {
                print("WEITERSCHAUEN \(f): DVD muss umgewandelt werden (Karte), naechste Kachel")
                druecke(app, .menu)
                Thread.sleep(forTimeInterval: 1)
                f = druecke(app, .right)
                continue
            }
            XCTAssertTrue(knopf.waitForExistence(timeout: 1), "Weiterschauen-Knopf auf der Detailseite")
            Thread.sleep(forTimeInterval: 1)
            if !knopf.isEnabled {
                print("WEITERSCHAUEN \(f): Fassung hier nicht abspielbar, Fokus \(fokus(app))")
                XCTAssertTrue(fokus(app).hasPrefix("abspielen:"), "gesperrt: Fokus auf dem Hinweisknopf, \(fokus(app))")
                druecke(app, .menu)
                Thread.sleep(forTimeInterval: 1)
                f = druecke(app, .right)
                continue
            }
            XCTAssertTrue(fokus(app).hasPrefix("weiter:"), "Fokus: \(fokus(app))")
            geprueft = true
            break
        }
        XCTAssertTrue(geprueft, "keine abspielbare Kachel mit Stand gefunden")
    }

    /// Erststart ohne Kopplung: Server finden (Bonjour) oder Adresse eingeben, dann Codefeld mit Fokus und Restzeit.
    func testErststartOhneKopplung() throws {
        guard let server = ProcessInfo.processInfo.environment["FILMHORT_SERVER"] else { throw XCTSkip("FILMHORT_SERVER fehlt") }
        let app = XCUIApplication()
        app.launchArguments = ["-ohne-server", "-einrichtung-hinweise", "aus"]
        app.launch()
        let adresse = app.textFields["server_adresse"]
        XCTAssertTrue(adresse.waitForExistence(timeout: 15), "Erststart zeigt Server finden")
        Thread.sleep(forTimeInterval: 1)
        var f = fokus(app)
        print("FOKUS Erststart: \(f)")
        // Nur den Bonjour-Treffer des Test-Servers nehmen (gleicher Port): im LAN koennen weitere Server stehen,
        // etwa ein Entwicklungsserver ohne TLS, mit dem keine Kopplung zustande kommt (docs/offen.md, Block 3)
        let port = URL(string: server)?.port.map { ":\($0)" } ?? ":48443"
        _ = app.buttons["gefunden:0"].waitForExistence(timeout: 8)
        let treffer = (0..<6).first { app.buttons["gefunden:\($0)"].exists && app.buttons["gefunden:\($0)"].label.contains(port) }
        print("BONJOUR " + (0..<6).compactMap { i in app.buttons["gefunden:\(i)"].exists ? app.buttons["gefunden:\(i)"].label : nil }.joined(separator: " | "))
        if let t = treffer {
            for _ in 0..<6 where f != "gefunden:0" && !f.hasPrefix("gefunden:") { f = druecke(app, .up) }
            for _ in 0..<6 where f != "gefunden:\(t)" { f = druecke(app, f < "gefunden:\(t)" ? .down : .up) }
            XCTAssertEqual(f, "gefunden:\(t)")
            druecke(app, .select)
        } else {
            // Kein Bonjour (anderes Netz): Adresse ueber die Bildschirmtastatur
            for _ in 0..<4 where f != "server_adresse" { f = druecke(app, .down) }
            XCTAssertEqual(f, "server_adresse")
            druecke(app, .select)
            app.typeText(server)
            druecke(app, .menu)
            Thread.sleep(forTimeInterval: 0.8)
            print("ADRESSE: \(adresse.value ?? "-")")
            f = druecke(app, .down)
            XCTAssertEqual(f, "verbinden")
            druecke(app, .select)
        }
        let code = app.textFields["code"]
        XCTAssertTrue(code.waitForExistence(timeout: 20), "Codefeld nach dem Verbinden")
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(fokus(app), "code", "Fokus springt aufs Codefeld")
        let rest = app.staticTexts["code_rest"]
        XCTAssertTrue(rest.waitForExistence(timeout: 3), "Restzeit unter den Kaestchen")
        print("KOPPLUNG \(rest.label)")
        // Engine 56: Geraetename und Server-Seite als QR-Code (tvOS hat keinen Browser)
        let name = app.descendants(matching: .any).matching(identifier: "koppel_geraetename").firstMatch
        XCTAssertTrue(name.exists, "Geraetename, unter dem der Server den Code zeigt")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "server_seite_oeffnen_qr").firstMatch.exists,
                      "Server-Seite als QR-Code")
        print("KOPPLUNG \(name.label)")
    }

    /// Serie als eine Kachel, darin Folgen mit der Fernbedienung, Menu zurueck auf dieselbe Folge. Erste Serie der
    /// Mediathek (Pi: Akte X, Demo-Server: Die Sternwarte von Oedmark), ohne feste Kennungen.
    func testSerienansichtMitFernbedienung() throws {
        let app = try mitServer()
        let serie = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'serie:'")).firstMatch
        XCTAssertTrue(serie.waitForExistence(timeout: 30), "Serie als ein Eintrag")
        let serieID = serie.identifier
        let einzeln = Set(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'")).allElementsBoundByIndex.map(\.identifier))
        Thread.sleep(forTimeInterval: 1.5)
        var f = fokus(app)
        // Vom Startfokus (erste Kachel bzw. Weiterschauen) nach unten in das Raster, dort nach links bzw. rechts zur Serie
        // Engine 51: Startseite; Serien stehen in ihrer eigenen Reihe unter den Filmen
        for _ in 0..<16 where f != serieID {
            f = druecke(app, f.hasPrefix("serie:") ? (vor(app, serieID, f) ? .right : .left) : .down)
        }
        XCTAssertEqual(f, serieID)
        druecke(app, .select)
        let folgeKnopf = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'folge:'")).firstMatch
        XCTAssertTrue(folgeKnopf.waitForExistence(timeout: 15), "Folgen der Serie")
        let folge = String(folgeKnopf.identifier.dropFirst("folge:".count))
        XCTAssertFalse(einzeln.contains("titel:\(folge)"), "Folge \(folge) nicht einzeln in der Mediathek")
        Thread.sleep(forTimeInterval: 1)
        let erste = fokus(app)
        print("FOKUS Serie \(serieID): \(erste)")
        XCTAssertTrue(erste.hasPrefix("folge:") || erste.hasPrefix("naechste:"), "Fokus in der Serienansicht: \(erste)")
        let zweite = druecke(app, .down)
        XCTAssertTrue(zweite.hasPrefix("folge:") && zweite != erste, "naechste Folge: \(zweite)")
        druecke(app, .select)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'abspielen:' OR identifier == 'umwandeln'")).firstMatch
            .waitForExistence(timeout: 15), "Detailseite der Folge")
        druecke(app, .menu)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(fokus(app), zweite, "Menu zurueck auf die Folge")
    }

    /// Steht `ziel` im Raster rechts von (bzw. unter) der Kachel `von`? Nach den Rahmen der beiden Knoepfe.
    func vor(_ app: XCUIApplication, _ ziel: String, _ von: String) -> Bool {
        let a = app.buttons[von].frame, b = app.buttons[ziel].frame
        return b.minY > a.maxY - 1 || (abs(b.minY - a.minY) < a.height / 2 && b.minX > a.minX)
    }

    /// Zuordnung in der Detailseite: Suche mit der Tastatur, bis zum Status rollen (tit-30 ist im iOS-Lauf bestaetigt).
    /// Erster Film eines Status vom Server (Pi: tit-30 bestaetigt, tit-7 vorschlag; Demo-Server: tit-2001, tit-2006)
    func film(_ status: String) throws -> (id: String, titel: String) {
        guard let d = ServerDaten.ausUmgebung else { throw XCTSkip("FILMHORT_SERVER und FILMHORT_TOKEN fehlen (TEST_RUNNER_…)") }
        guard let f = d.film(status: status) else { throw XCTSkip("Server ohne Film mit Status \(status)") }
        return f
    }

    /// Film der Pruefliste mit den meisten Kandidaten (GET /pruefen; Pi: tit-207 mit 5, Demo-Server: tit-2006 mit 2)
    func pruefFilm() throws -> (id: String, titel: String) {
        guard let d = ServerDaten.ausUmgebung else { throw XCTSkip("FILMHORT_SERVER und FILMHORT_TOKEN fehlen (TEST_RUNNER_…)") }
        let filme = d.eintraege("/pruefen?limit=500").compactMap { e -> (String, String, Int)? in
            guard let t = e["titel"] as? [String: Any], t["art"] as? String == "film", let id = t["id"] as? String,
                  let name = t["titel"] as? String else { return nil }
            return (id, name, (e["kandidaten"] as? [Any])?.count ?? 0)
        }
        guard let f = filme.max(by: { $0.2 < $1.2 }), f.2 >= 2 else { throw XCTSkip("Pruefliste ohne Film mit zwei Kandidaten") }
        return (f.0, f.1)
    }

    /// Mediathek: Suchfeld oben, Text eingeben, dann mit "runter" ueber Genre-Leiste und Filter bis in die Kacheln und
    /// links/rechts bis zum Titel; OK oeffnet die Detailseite
    func sucheUndOeffne(_ app: XCUIApplication, _ text: String, _ id: String) {
        // Engine 51: Suchfeld nur im Reiter Suche (Start mit -app.startseite suche)
        XCTAssertTrue(element(app, "suche").waitForExistence(timeout: 30), "Reiter Suche")
        Thread.sleep(forTimeInterval: 1.5)
        var f = fokus(app)
        // Das Suchfeld steht ueber der Leiste (Server, Jahre, Genres), darueber die Reiter: hoch bis Suchfeld oder Reiter
        for _ in 0..<6 where f != "suche" && !f.hasPrefix("(9 ") { f = druecke(app, .up) }
        if f.hasPrefix("(9 ") { f = druecke(app, .down) }
        XCTAssertEqual(f, "suche", "Suchfeld oben erreichbar")
        druecke(app, .select)
        app.typeText(text)
        druecke(app, .menu)
        XCTAssertTrue(app.buttons["titel:\(id)"].waitForExistence(timeout: 10), "Treffer \(id)")
        // Die Genre-Leiste (GET /genres) steht zwischen Suchfeld und Kacheln
        f = druecke(app, .down)
        for _ in 0..<6 where !f.hasPrefix("titel:") && !f.hasPrefix("serie:") { f = druecke(app, .down) }
        for _ in 0..<3 where f != "titel:\(id)" { f = druecke(app, .left) }
        for _ in 0..<6 where f != "titel:\(id)" { f = druecke(app, .right) }
        XCTAssertEqual(f, "titel:\(id)")
        druecke(app, .select)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'abspielen:' OR identifier == 'umwandeln'"))
            .firstMatch.waitForExistence(timeout: 15), "Detailseite")
    }

    func testZuordnungSichtbar() throws {
        let (id, name) = try film("bestaetigt")
        let app = try mitServer(startseite: "suche")
        sucheUndOeffne(app, name, id)
        let status = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'zuordnung_status:'")).firstMatch
        var n = 0
        while !status.exists, n < 40 { remote.press(.down); Thread.sleep(forTimeInterval: 0.3); n += 1 }
        XCTAssertTrue(status.exists, "Zuordnung nach \(n) Schritten erreicht")
        print("ZUORDNUNG tvOS nach \(n) Schritten: \(status.label)")
        XCTAssertTrue(["zuordnung_status:bestaetigt", "zuordnung_status:vorschlag"].contains(status.identifier), status.identifier)
    }

    /// Zuordnung mit der Fernbedienung erreichbar: Film der Pruefliste mit den meisten Kandidaten (Pi tit-207, Demo tit-2006;
    /// anderer Titel ueber FILMHORT_ZUORDNUNG_TITEL/_SUCHE), nur "runter" bis zu den Belegen, den Kandidaten und "Zuordnung bestaetigen",
    /// Schritte gezaehlt; dann "hoch" zurueck zum ersten Beleg. Ausgeloest wird nichts (kein OK auf den Knoepfen).
    func testZuordnungMitFernbedienung() throws {
        let env = ProcessInfo.processInfo.environment
        let vorschlag = try pruefFilm()
        let titel = env["FILMHORT_ZUORDNUNG_TITEL"] ?? vorschlag.id
        let suche = env["FILMHORT_ZUORDNUNG_SUCHE"] ?? vorschlag.titel
        print("ZUORDNUNG Titel \(titel) (\(suche))")
        let app = try mitServer(startseite: "suche")
        sucheUndOeffne(app, suche, titel)
        // Pruefliste laedt im Hintergrund (am Pi 860 Eintraege); erst wenn Kandidaten da sind, zaehlen
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'kandidat:'")).firstMatch
            .waitForExistence(timeout: 30), "Kandidaten geladen")
        Thread.sleep(forTimeInterval: 1)
        var weg: [String] = [fokus(app)]
        var erreicht: [String: Int] = [:]
        var gleich = 0
        for n in 1...200 { // Filme mit mehreren Fassungen und vielen Spuren (Pi: Alien: Covenant, ueber 100 Zeilen)
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.5)
            let jetzt = fokus(app)
            gleich = jetzt == weg.last ? gleich + 1 : 0
            weg.append(jetzt)
            for p in ["beleg:", "kandidat:", "zuordnung_bestaetigen"] where jetzt.hasPrefix(p) && erreicht[p] == nil { erreicht[p] = n }
            if jetzt == "zuordnung_bestaetigen" || gleich >= 3 { break }
        }
        print("ZUORDNUNG Weg runter: \(weg.joined(separator: " > "))")
        print("ZUORDNUNG Schritte: Beleg \(erreicht["beleg:"] ?? -1), Kandidat \(erreicht["kandidat:"] ?? -1), Bestaetigen \(erreicht["zuordnung_bestaetigen"] ?? -1)")
        XCTAssertNotNil(erreicht["beleg:"], "Belege mit der Fernbedienung erreichbar")
        XCTAssertNotNil(erreicht["kandidat:"], "Kandidaten erreichbar")
        XCTAssertNotNil(erreicht["zuordnung_bestaetigen"], "Bestaetigen erreichbar")
        // Der als aktuell markierte Kandidat ist inaktiv und wird uebersprungen
        let kandidaten = Set(weg.filter { $0.hasPrefix("kandidat:") })
        print("ZUORDNUNG Kandidaten im Fokus: \(kandidaten.sorted())")
        // zurueck nach oben bis zum ersten Beleg
        var hoch = 0
        var f = fokus(app)
        while f != "beleg:0", hoch < 60 { remote.press(.up); Thread.sleep(forTimeInterval: 0.5); f = fokus(app); hoch += 1 }
        print("ZUORDNUNG zurueck zu beleg:0 in \(hoch) Schritten")
        XCTAssertEqual(f, "beleg:0")
    }

    /// Accessibility-Audit wie auf iOS (App/UITests-iOS/BarrierefreiheitTests.swift): Mediathek und Detailseite,
    /// Befunde als "AUDIT …"-Zeilen; schlaegt nicht fehl (tvOS meldet vor allem Fokus- und Kontrastfragen, siehe
    /// docs/barrierefreiheit.md).
    func testAudit() throws {
        let app = try mitServer()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'")).firstMatch.waitForExistence(timeout: 30))
        func pruefe(_ bildschirm: String) throws {
            Thread.sleep(forTimeInterval: 1.5)
            var n = 0
            try app.performAccessibilityAudit { issue in
                n += 1
                print("AUDIT \(bildschirm) | \(issue.auditType.rawValue) | \(issue.element?.identifier ?? "-") | \(issue.element?.label ?? "") | \(issue.compactDescription)")
                return true
            }
            print("AUDIT \(bildschirm): \(n) Befunde")
        }
        try pruefe("mediathek")
        druecke(app, .select)
        _ = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'abspielen:' OR identifier BEGINSWITH 'weiter:' OR identifier BEGINSWITH 'folge:'")).firstMatch
            .waitForExistence(timeout: 20)
        try pruefe("detail")
    }

    // MARK: Fokus-Befunde aus Lauf AQ (Auftrag Engine 50, docs/offen.md 2a (4))

    static let steuerPort = 47861

    /// Steuerung der App im Testlauf (Token "t"): Status und JSON
    @discardableResult
    func steuere(_ pfad: String, _ koerper: String? = nil) -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(Self.steuerPort)/api/v1" + pfad)!, timeoutInterval: 20)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        if let koerper { r.httpMethod = "POST"; r.httpBody = Data(koerper.utf8); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        var daten: Data?, status = 0
        let fertig = expectation(description: pfad)
        URLSession.shared.dataTask(with: r) { d, a, _ in daten = d; status = (a as? HTTPURLResponse)?.statusCode ?? 0; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 25)
        return (status, daten.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
    }

    func mitDemoUndSteuerung() throws -> XCUIApplication {
        guard let demo = ProcessInfo.processInfo.environment["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "start", "-server", demo, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(Self.steuerPort), "-steuerung-token", "t"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'titel:'")).firstMatch.waitForExistence(timeout: 30))
        return app
    }

    /// fokus_bewegen auf dem Auswahl-Bildschirm: unter der Adresse liegt nur der gesperrte Abspielen-Knopf, also kein
    /// Ziel (vorher riet die Reihenfolge den Knopf Einstellungen der Werkzeugleiste, und der Fokus sprang zurueck auf
    /// mediathek). Einstellungen erreicht die echte Taste hoch.
    func testFokusBewegenAuswahl() throws {
        let app = try mitDemoUndSteuerung()
        XCTAssertEqual(steuere("/ansicht", #"{"bildschirm":"auswahl"}"#).0, 200)
        Thread.sleep(forTimeInterval: 1.5)
        var f = fokus(app)
        for _ in 0..<4 where f != "mediathek" { f = druecke(app, .up) }
        let r1 = steuere("/ansicht/fokus", #"{"richtung":"runter"}"#).1
        XCTAssertEqual(r1["fokus"] as? String, "adresse", "\(r1)")
        let r2 = steuere("/ansicht/fokus", #"{"richtung":"runter"}"#).1
        print("FOKUS_BEWEGEN auswahl runter: \(r2)")
        XCTAssertEqual(r2["fokus"] as? String, "adresse", "bleibt auf der Adresse: \(r2)")
        XCTAssertEqual(r2["bewegt"] as? Bool, false)
        XCTAssertFalse((r2["hinweis"] as? String ?? "").contains("einstellungen"), "\(r2)")
        let e = steuere("/ansicht").1["elemente"] as? [[String: Any]] ?? []
        XCTAssertEqual(e.first?["id"] as? String, "einstellungen", "Werkzeugleiste vorn")
        // Echte Taste: von der Mediathek hoch in die Werkzeugleiste
        f = druecke(app, .up)
        f = f == "mediathek" ? druecke(app, .up) : f
        f = f == "mediathek" ? druecke(app, .up) : f
        print("FOKUS auswahl nach hoch: \(f)")
        XCTAssertTrue(f == "einstellungen" || f.hasPrefix("(9 "), "Einstellungen mit der Taste: \(f)")
    }

    /// Detailseite (tit-2002, Kapitel und Herz): mit echter Taste ganz hinunter und wieder hinauf bis zum Herz
    /// (Lauf AQ: "hoch von weiter auf merken nicht angenommen, auch mit echter Taste").
    func testDetailseiteRunterUndHoch() throws {
        let app = try mitDemoUndSteuerung()
        XCTAssertEqual(steuere("/link", #"{"url":"cinevia://titel/tit-2002"}"#).0, 200)
        XCTAssertTrue(element(app, "merken").waitForExistence(timeout: 15), "Detailseite mit Herz")
        Thread.sleep(forTimeInterval: 1.5)
        var weg = [fokus(app)]
        for _ in 0..<12 {
            let f = druecke(app, .down)
            if f == weg.last { break }
            weg.append(f)
        }
        print("DETAIL runter: \(weg.joined(separator: " > "))")
        let knoepfe0 = { (k: String) in k.hasPrefix("weiter:") || k.hasPrefix("abspielen:") || k == "kapitel_zeigen" || k == "merken" }
        var hoch = [weg.last ?? ""]
        for _ in 0..<16 {
            let f = druecke(app, .up)
            if f == hoch.last { break }
            hoch.append(f)
            if knoepfe0(f) { break }
        }
        // Neue Detailseite (Engine 51): das Herz steht rechts in der Reihe der Knoepfe
        let knoepfe = { (k: String) in k.hasPrefix("weiter:") || k.hasPrefix("abspielen:") || k == "kapitel_zeigen" || k == "merken" }
        XCTAssertTrue(knoepfe(hoch.last ?? ""), "mit der Taste hinauf bis zu den Knoepfen: \(hoch)")
        for _ in 0..<4 where hoch.last != "merken" { hoch.append(druecke(app, .right)) }
        print("DETAIL hoch: \(hoch.joined(separator: " > "))")
        XCTAssertEqual(hoch.last, "merken", "mit der Taste hinauf bis zum Herz")
        // fokus_bewegen von unten: probiert nach den Nachbarn im Fenster die Reihenfolge, nie `zurueck`
        _ = druecke(app, .down, 3)
        let r = steuere("/ansicht/fokus", #"{"richtung":"runter"}"#).1
        print("FOKUS_BEWEGEN detail runter: \(r)")
        XCTAssertFalse((r["hinweis"] as? String ?? "").contains("zurueck"), "\(r)")
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }
}

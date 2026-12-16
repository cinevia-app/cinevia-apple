import XCTest

/// Accessibility-Audit (XCUIApplication.performAccessibilityAudit) ueber die wichtigsten Bildschirme: Mediathek, Serie,
/// Detailseite, Einstellungen. Jeder Befund wird als Zeile "AUDIT <bildschirm> | <art> | <kennung> | <beschreibung>"
/// ausgegeben; der Test schlaegt nur bei Befunden fehl, die nicht in `bekannt` stehen (siehe docs/barrierefreiheit.md).
/// Laeuft in jeder Sprache (`-testLanguage en`), Kennungen statt Texte. Umgebung wie MediathekTests.
@MainActor
final class BarrierefreiheitTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    private var offen: [String] = []

    /// Befunde, die bewusst bleiben (Begruendung in docs/barrierefreiheit.md, Abschnitt "Bekannte Befunde").
    /// Schluessel: Bildschirm, Art und Kennung bis zum ersten ":" ("-" ohne Kennung). Es sind Bestandteile des Systems
    /// (Abschnittskoepfe und -fuesse von Listen, Fertig-Knopf, Menue-Auswahl), die ihre Schrift selbst begrenzen.
    static let bekannt: Set<String> = [
        "mediathek kontrast -",                // Name auf dem Platzhalter-Poster bzw. Poster als Hintergrund des Kachelnamens
        "mediathek text-abgeschnitten -",      // Kachelname nach zwei Zeilen gekuerzt; voll im VoiceOver-Label des Knopfs
        "mediathek dynamic-type -",
        "mediathek element -",                 // Name/Jahr auf dem Platzhalter-Poster: Teil des Kachelknopfs (Label = Name); nicht in jedem Lauf            // Unterzeile der Weiterschauen-Kacheln (feste Kachelbreite)
        "serie element -",                     // Schrift im Posterbild (Demo-Poster tragen den Titel); Poster ist Schmuck und ausgeblendet
        "detail element -",                    // dito auf der Detailseite
        "detail text-abgeschnitten -",         // Inhaltstext: steht ganz da (Bildschirmfoto der App 09.11.2026), Silbentrennung loest den Befund aus
        "serie dynamic-type staffel",          // Abschnittskopf der Liste: das System deckelt die Groesse
        "serie text-abgeschnitten -",          // "Weiter mit S01E02": Knopftext in der Kopfzeile, voll im VoiceOver-Label
        "detail text-abgeschnitten meta",      // Beschreibungszeile ("Krimiserie von …") umbrochen, wie metadaten meta
        "detail dynamic-type -",               // "Kapitel (12)", Spielbarkeitsgrund (caption) in der Liste
        "einstellungen kontrast -",            // Fertig-Knopf (Glas) und Abschnittsfuesse in Systemfarbe
        "einstellungen dynamic-type -",        // Fertig-Knopf, Picker-Beschriftung, Abschnittsfuss
        "einstellungen text-abgeschnitten -",  // Picker-Wert "Wie das System (…)" im Menue gekuerzt
        "metadaten element -",                 // wie detail: Schrift im Demo-Poster
        "metadaten text-abgeschnitten -",      // wie detail: Handlung mit Silbentrennung
        "metadaten text-abgeschnitten meta",   // umbrochene Felder (Originaltitel, Handlung, Besetzung): Rahmenhoehe = Zeilen x Zeilenhoehe, nichts gekuerzt (RAHMEN-Ausgabe)
        // Nachweis des Hintergrundbildes (tit-2002, TMDB) im Kopf: wie meta; bis 73d40f0 unter "-" (Engine 45: im Bild
        // der App ganz lesbar, build/pruefung-49/ios-tit-2002.png, Satz in zwei Zeilen, Seite in einer)
        "metadaten text-abgeschnitten bildnachweis_hintergrund_text",
        "metadaten text-abgeschnitten bildnachweis_hintergrund_seite",
        "metadaten dynamic-type -",            // wie detail
        "metadaten kontrast meta",             // Kopf ueber dem abgedunkelten Hintergrundbild (Beispielserver seit fd36184): Audit misst gegen die Bildebene, auch beim weissen Inhaltstext; am Bildschirmfoto 7-9:1 (nebentext) bzw. 21:1 (weiss)
        "gesperrt element -",                  // wie detail: Schrift im Demo-Poster
        "gesperrt kontrast -",                 // Abschnittskopf "Gesperrt durch die Altersfreigabe" in Systemfarbe
        // Neue Oberflaeche (Engine 51): Text ueber der Hintergrund-Ebene (Bild bzw. unscharfes Plakat unter zwei Verlaeufen);
        // das Audit misst gegen die Bildebene ohne die Verlaeufe, wie "metadaten kontrast meta"
        "serie kontrast -",
        "detail kontrast -",                   // Ueberschrift "Fassung" (Palette.text, fett) ueber dem Verlauf links
        "umwandeln kontrast -",
        "gesperrt text-abgeschnitten -",       // kleiner Navigationstitel "Titel (Jahr)": das System kuerzt ihn, voll im Kopf
        "umwandeln text-abgeschnitten -",      // dito
        "umwandeln-auftrag text-abgeschnitten -", // dito, dazu Text der Karte in der Listenzeile (Groesse vom System begrenzt)
        "nicht-verfuegbar text-abgeschnitten -",  // kleiner Navigationstitel
        "altersfreigabe text-abgeschnitten -", // Abschnittsfuss "PIN der Altersfreigabe eingeben." (System, wie einstellungen)
        "filter kontrast -",                   // wie mediathek
        "filter dynamic-type -",               // wie mediathek
        "filter text-abgeschnitten -",         // wie mediathek
        "umwandeln element -",                 // Detailseite der DVD mit Karte: wie detail (Schrift im Demo-Poster)
        "umwandeln text-abgeschnitten meta",   // wie detail
        "umwandeln dynamic-type -",            // Ueberschrift und Text der Karte (headline, callout) in der Liste: wie detail
        "umwandeln dynamic-type umwandeln_anlegen", // Knopf in der Listenzeile: Groesse vom System begrenzt, wie einstellungen
        "detail dynamic-type umwandeln_anlegen", // Pi: Folge als DVD ohne Fassung umgewandelt zeigt die Karte, wie umwandeln
        "detail dynamic-type abspielen",       // Demo-Server: Folge mit Stand, "Von vorn" als Knopf in der Listenzeile, wie auftraege
        "umwandeln-auftrag element -",         // wie umwandeln
        "umwandeln-auftrag text-abgeschnitten meta",
        "umwandeln-auftrag dynamic-type -",    // wie umwandeln, dazu "Platz 2 in der Warteschlange"
        "umwandeln-auftrag kontrast -",        // ohne Element; am Bildschirmfoto der App nur Primaertext und nebentext auf Weiss
        "auftraege dynamic-type auftrag_abbrechen", // Knopf in der Listenzeile, wie einstellungen
        "auftraege dynamic-type -",            // Abschnittsfuss unter "DVDs, die … umgewandelt werden muessen" (System, wie einstellungen)
        "serie dynamic-type -",                // Knopf "Staffel fuer dieses Geraet umwandeln" in der Listenzeile, wie auftraege
        "auftraege kontrast -",                // Abschnittsfuesse in Systemfarbe (nearly passed), wie einstellungen
        "auftraege kontrast umwandler_uebersicht", // Abschnittskopf "Warteschlange" (System, nearly passed) mit Kennung, wie umwandler_einstellungen; im Bild, sobald der Demo-Umwandler eine Uebersicht liefert
        "auftraege dynamic-type dvds_einreihen", // Knopf "Alle DVDs fuer dieses Geraet umwandeln" in der Listenzeile, wie auftrag_abbrechen
        "auftraege-umwandler kontrast -",      // Abschnittsfuss, Picker-Werte und Schalter in Systemfarben, wie einstellungen
        "auftraege-umwandler dynamic-type -",  // Schalter- und Picker-Beschriftungen, Abschnittsfuss, wie einstellungen
        "auftraege-umwandler dynamic-type auftrag_abbrechen", // wie auftraege
        "auftraege-umwandler kontrast umwandler_einstellungen", // Abschnittskopf "Umwandler" (System, nearly passed) mit Kennung; ist er im Bild (Uebersicht mit laeuft_seit), wie die Koepfe ohne Kennung
        "auftraege-umwandler dynamic-type umwandler_einstellungen", // derselbe Abschnittskopf, Schrift vom System
        "einreihen kontrast -",                // Abschnittskoepfe und -fuesse des Blatts in Systemfarbe, wie einstellungen
        "einreihen kontrast einreihen_abbrechen", // "Abbrechen" in der Werkzeugleiste (Glas), wie der Fertig-Knopf
        "einreihen dynamic-type -",            // Abschnittskopf und -fuesse, wie einstellungen
        "einreihen dynamic-type einreihen_abbrechen", // Werkzeugleiste, wie der Fertig-Knopf
        "einreihen dynamic-type einreihen_bestaetigen", // Knopf in der Listenzeile, wie auftraege
        "einreihen dynamic-type einreihen_einzeln", // Knopf in der Listenzeile, wie auftraege
        "einreihen text-abgeschnitten -",      // Abschnittsfuss (System, wie altersfreigabe)
        "nicht-verfuegbar element -",          // Detailseite eines nicht verfuegbaren Titels: wie detail (Schrift im Demo-Poster)
        "nicht-verfuegbar kontrast meta",      // wie metadaten: Kopf ueber dem abgedunkelten Hintergrundbild
        "nicht-verfuegbar text-abgeschnitten meta", // wie metadaten
        // Nachweis des Hintergrundbildes (Engine 44) im selben Kopf: wie meta; im Bild der App ganz lesbar
        // (build/pruefung-48/ios-tit-2001.png, zwei Zeilen Nachweis, zwei Zeilen Seite)
        "nicht-verfuegbar text-abgeschnitten bildnachweis_hintergrund_text",
        "nicht-verfuegbar text-abgeschnitten bildnachweis_hintergrund_seite",
        "nicht-verfuegbar dynamic-type -",     // wie detail
        "nicht-verfuegbar dynamic-type abspielen", // wie detail
        "nicht-verfuegbar dynamic-type nicht_verfuegbar", // Hinweis als Label in der Listenzeile, wie die Karte umwandeln
        "nicht-verfuegbar text-abgeschnitten nicht_verfuegbar", // einzeilig; der Audit misst den Rahmen der Zeile (370x52), nicht den Text
        "nicht-abspielbar dynamic-type -",     // Abschnittsfuss (System, wie einstellungen)
        "detail dynamic-type nicht_verfuegbar", // Pi: der geoeffnete Titel ist gerade nicht verfuegbar (Abbild fehlt); Hinweis als Label, wie nicht-verfuegbar
        "detail kontrast meta",                // Pi: Kopfzeilen (etwa meta:folge "S01E05 · …") ueber dem Hintergrundbild des Titels, wie metadaten
        "nicht-abspielbar text-abgeschnitten -", // derselbe zweizeilige Abschnittsfuss ohne Element (System, wie altersfreigabe)
        "server_stand kontrast -",             // Abschnittskoepfe/-fuesse und Werte von LabeledContent in Systemfarbe (nearly passed), wie einstellungen; "Protokoll" beim Rollen unter der Navigationsleiste
        "server_stand dynamic-type -",         // LabeledContent, Schalter, Uhrzeit-Auswahl, Abschnittsfuss: Schrift vom System, wie einstellungen
        "server_stand dynamic-type verwaist",  // Zeile der Quelle in der Liste (caption), Groesse vom System begrenzt, wie einstellungen
        "server_stand dynamic-type aufraeumen_text", // dito
        "server_stand kontrast aufraeumen",    // Knopf "Aufraeumen …" in der Listenzeile (System, nearly passed), wie auftraege
        "server_stand dynamic-type aufraeumen", // dito, wie auftraege auftrag_abbrechen
        "server_stand dynamic-type quelle_scannen", // Knoepfe "Jetzt einlesen", "Dateien anzeigen", Filter in der Listenzeile, wie aufraeumen
        "server_stand dynamic-type quelle_inhalt",
        "server_stand dynamic-type quelle_filter",
        // Dateien der Quelle aufgeklappt: die Zeilen datei:… ohne Befund; sonst dieselben Arten wie server_stand
        "server_stand_dateien kontrast -",     // wie server_stand; "Last" und die Lastzeile oben beim Rollen unter der Navigationsleiste (failed)
        "server_stand_dateien dynamic-type -", // wie server_stand
        "server_stand_dateien text-abgeschnitten -", // Abschnittsfuss Sicherung (Systemtext, die App kuerzt nicht); nur aufgeklappt gemeldet
        "server_stand_dateien dynamic-type quelle_scannen",
        "server_stand_dateien dynamic-type quelle_inhalt",
        "server_stand_dateien dynamic-type quelle_filter",
        "server_stand_dateien dynamic-type quelle_mehr",
    ]

    override func setUp() async throws {
        continueAfterFailure = true
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Oeffnet das Element ueber die Steuerung der App (wie ansicht_navigieren aktivieren): Kacheln unterhalb des
    /// Bildschirms trifft ein Tippen nicht zuverlaessig, und der Weg haengt so nicht an Layout oder Sprache.
    func tippe(_ app: XCUIApplication, _ id: String) { navigiere(["aktivieren": id]) }

    /// ansicht_navigieren der Steuerung (POST /ansicht), z. B. `["titel_id": "tit-2005"]`
    func navigiere(_ eingabe: [String: String]) {
        let id = eingabe.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        var r = URLRequest(url: URL(string: "http://127.0.0.1:47883/api/v1/ansicht")!)
        r.httpMethod = "POST"
        r.setValue("Bearer audit", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: eingabe)
        let fertig = expectation(description: id)
        var status = 0
        URLSession.shared.dataTask(with: r) { _, a, _ in status = (a as? HTTPURLResponse)?.statusCode ?? 0; fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 30) // nach langer Suite wartete bildschirm=auftraege (GET /auftraege) ueber 15 s
        XCTAssertEqual(status, 200, "ansicht \(id)")
    }

    /// `details` eines Elements der aktuellen Ansicht (GET /ansicht der Steuerung)
    func ansichtDetails(_ elementID: String) -> String? {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:47883/api/v1/ansicht")!)
        r.setValue("Bearer audit", forHTTPHeaderField: "Authorization")
        let fertig = expectation(description: "ansicht lesen")
        nonisolated(unsafe) var details: String?
        URLSession.shared.dataTask(with: r) { d, _, _ in
            let o = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let e = (o?["elemente"] as? [[String: Any]])?.first { $0["id"] as? String == elementID }
            details = e?["details"] as? String
            fertig.fulfill()
        }.resume()
        wait(for: [fertig], timeout: 15)
        return details
    }

    func pruefe(_ app: XCUIApplication, _ bildschirm: String) throws {
        Thread.sleep(forTimeInterval: 1.5)
        var n = 0
        try app.performAccessibilityAudit { issue in
            n += 1
            let id = issue.element?.identifier ?? ""
            let text = issue.element?.label ?? ""
            let art = Self.name(issue.auditType)
            let rahmen = issue.element.map { e in "\(Int(e.frame.minX)),\(Int(e.frame.minY)) \(Int(e.frame.width))x\(Int(e.frame.height)) \(e.elementType.rawValue)" } ?? "-"
            print("AUDIT \(bildschirm) | \(art) | \(id.isEmpty ? "-" : id) | \(text) | \(issue.compactDescription) | \(rahmen)")
            let schluessel = "\(bildschirm) \(art) \(id.split(separator: ":").first.map(String.init) ?? "-")"
            if !Self.bekannt.contains(schluessel) { self.offen.append("\(bildschirm) \(art) \(id) \(text)") }
            return true
        }
        print("AUDIT \(bildschirm): \(n) Befunde")
    }

    static func name(_ t: XCUIAccessibilityAuditType) -> String {
        switch t {
        case .contrast: "kontrast"
        case .elementDetection: "element"
        case .hitRegion: "trefferflaeche"
        case .sufficientElementDescription: "beschreibung"
        case .dynamicType: "dynamic-type"
        case .textClipped: "text-abgeschnitten"
        case .trait: "eigenschaft"
        default: "art-\(t.rawValue)"
        }
    }

    func testAudit() throws {
        guard let server = env["FILMHORT_SERVER"], let token = env["FILMHORT_TOKEN"] else { throw XCTSkip("FILMHORT_SERVER bzw. Token fehlen") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", token, "-steuerung-port", "47883", "-steuerung-token", "audit"]
            + (env["FILMHORT_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        // irgendeine Kachel: die gesuchte Serie kann unterhalb des Bildschirms liegen (lazy), aktivieren geht trotzdem
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'serie:' OR identifier BEGINSWITH 'titel:'"))
            .firstMatch.waitForExistence(timeout: 30), "Mediathek")
        try pruefe(app, "mediathek")

        // Serie und Folge: FILMHORT_SERIE/_FOLGE, sonst die erste Serie der Mediathek und ihre erste Folge (Pi: Akte X,
        // Demo-Server: Die Sternwarte von Oedmark), ohne feste Kennungen
        let serieKachel = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'serie:'")).firstMatch
        let serie = env["FILMHORT_SERIE"] ?? (serieKachel.waitForExistence(timeout: 10) ? String(serieKachel.identifier.dropFirst("serie:".count)) : "")
        XCTAssertFalse(serie.isEmpty, "Serie in der Mediathek")
        tippe(app, "serie:\(serie)")
        let folgeZeile = env["FILMHORT_FOLGE"].map { element(app, "folge:\($0)") }
            ?? app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'folge:'")).firstMatch
        XCTAssertTrue(folgeZeile.waitForExistence(timeout: 15), "Serie")
        let folge = String(folgeZeile.identifier.dropFirst("folge:".count))
        try pruefe(app, "serie")

        tippe(app, "folge:\(folge)")
        // Fassungen (abspielen:) oder, bei einer DVD ohne Fassung umgewandelt, die Karte (umwandeln)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'abspielen:' OR identifier == 'umwandeln'")).firstMatch
            .waitForExistence(timeout: 15), "Detailseite")
        try pruefe(app, "detail")

        // Einstellungen: ueber die Steuerleiste der ersten Seite
        while app.navigationBars.buttons.element(boundBy: 0).exists, !element(app, "einstellungen").isHittable {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        if element(app, "einstellungen").exists {
            element(app, "einstellungen").tap()
            // Die Liste legt Zeilen erst an, wenn sie sichtbar werden (seit "Bildrate anpassen" steht die Startseite tiefer)
            XCTAssertTrue(element(app, "app.naechste_folge").waitForExistence(timeout: 5) || element(app, "app.bildrate_anpassen").exists,
                          "Einstellungen")
            for _ in 0..<4 where !element(app, "app.startseite").exists {
                app.swipeUp()
                Thread.sleep(forTimeInterval: 0.4)
            }
            XCTAssertTrue(element(app, "app.startseite").waitForExistence(timeout: 5), "Einstellungen")
            try pruefe(app, "einstellungen")
        }
        XCTAssertTrue(offen.isEmpty, "Neue Befunde:\n" + offen.joined(separator: "\n"))
    }

    /// Die Ansichten fuer Metadaten, Filter und Altersfreigabe gegen den Demo-Server (erfundene Metadaten):
    /// Filterleiste, Detailseite mit allen Feldern, Serie mit Folgentexten, gesperrte Detailseite (FSK 18 bei Grenze 16),
    /// Einstellungsseite der Altersfreigabe vor und nach der PIN.
    ///
    ///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test … -only-testing:Cinevia-iOS-UITests/BarrierefreiheitTests
    /// Neue Ansichten der Engine-Sitzung 9 gegen den Beispielserver (zwei Profile): Karte "Wer schaut?" und die
    /// Einstellungen mit der Profilzeile.
    func testAuditProfile() throws {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo",
                               "-steuerung-port", "47883", "-steuerung-token", "audit", "-profilwahl", "an"]
        app.launch()
        XCTAssertTrue(element(app, "profilwahl").waitForExistence(timeout: 30), "Karte Wer schaut?")
        XCTAssertTrue(element(app, "profil:pro-2").waitForExistence(timeout: 5))
        try pruefe(app, "profilwahl")
        element(app, "profil:pro-1").tap()
        XCTAssertTrue(element(app, "profilwahl").waitForNonExistence(timeout: 8), "Karte zu")
        navigiere(["bildschirm": "einstellungen"])
        XCTAssertTrue(element(app, "profil_wechseln").waitForExistence(timeout: 8), "Einstellungen mit Profilzeile")
        try pruefe(app, "einstellungen")
        XCTAssertTrue(offen.isEmpty, "Neue Befunde:\n" + offen.joined(separator: "\n"))
    }

    func testAuditMetadatenUndAltersfreigabe() throws {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo",
                               "-steuerung-port", "47883", "-steuerung-token", "audit",
                               "-app.altersfreigabe", "16", "-altersfreigabe-pin", "4711"]
        app.launch()
        XCTAssertTrue(element(app, "genre:alle").waitForExistence(timeout: 30), "Filterleiste")
        tippe(app, "genre:krimi")
        // Krimi bei Grenze 16: nur Hafenamt (Faehre ist FSK 18)
        XCTAssertTrue(element(app, "serie:ser-n-hafenamt-lindholm").waitForExistence(timeout: 10), "Krimi gefiltert")
        try pruefe(app, "filter")
        tippe(app, "genre:krimi")

        navigiere(["titel_id": "tit-2002"])
        XCTAssertTrue(element(app, "meta:fsk").waitForExistence(timeout: 15), "Detailseite mit Metadaten")
        for k in ["kopf", "genres", "originaltitel", "inhalt", "beschreibung", "regie", "besetzung"] {
            let e = element(app, "meta:\(k)")
            // Neue Detailseite (Engine 51): Genres stehen in meta:kopf, nicht jeder Titel hat jedes Feld
            guard e.exists else { continue }
            print("RAHMEN meta:\(k) \(e.frame) \(e.label.count) Zeichen")
        }
        try pruefe(app, "metadaten")

        navigiere(["bildschirm": "mediathek"])
        tippe(app, "serie:ser-n-hafenamt-lindholm")
        XCTAssertTrue(element(app, "folgentext:tit-2101").waitForExistence(timeout: 15), "Serie mit Folgentexten")
        try pruefe(app, "serie")

        navigiere(["titel_id": "tit-2005"])
        XCTAssertTrue(element(app, "gesperrt").waitForExistence(timeout: 15), "FSK 18 bei Grenze 16 gesperrt")
        try pruefe(app, "gesperrt")

        navigiere(["bildschirm": "einstellungen"])
        XCTAssertTrue(element(app, "profil_wechseln").waitForExistence(timeout: 10) || element(app, "app.startseite").exists, "Einstellungen")
        // Mit Profilen (Beispielserver) steht die Profilzeile oben; die Altersfreigabe liegt dann unterhalb des Bildes
        for _ in 0..<6 where !element(app, "altersfreigabe_aendern").isHittable {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertTrue(element(app, "altersfreigabe_aendern").waitForExistence(timeout: 10), "Einstellungen: Altersfreigabe")
        // in der Steuerung bewusst nicht aktivierbar (PIN dort ueber altersfreigabe_setzen)
        element(app, "altersfreigabe_aendern").tap()
        let pin = element(app, "freigabe_pin")
        XCTAssertTrue(pin.waitForExistence(timeout: 10), "PIN-Abfrage")
        // Eingabe und Auswahl nach der PIN prueft MetadatenTests.testAltersfreigabe (nach dem Audit nimmt das sichere Feld
        // im Simulator keinen Tastaturfokus mehr an)
        try pruefe(app, "altersfreigabe")
        XCTAssertTrue(offen.isEmpty, "Neue Befunde:\n" + offen.joined(separator: "\n"))
    }

    /// Einstellungen > Server-Stand gegen einen echten Server ab 0.2.0 (Auftrag Engine 12, Punkt 2), etwa einen lokal
    /// gebauten aus dem Submodul mit einer Quelle und einer verwaisten Sidecar (Datei geloescht, `.mediathek.json` bleibt).
    /// Audit der Seite, dann Aufraeumen wie ein Mensch: Vorschau, Aufraeumen, Bestaetigen; danach keine verwaiste Sidecar
    /// mehr. Nie gegen den Pi (verschiebt Dateien am Server):
    ///
    ///     TEST_RUNNER_FILMHORT_SERVER_SEITE=http://127.0.0.1:8798 TEST_RUNNER_FILMHORT_SERVER_SEITE_TOKEN=<pflegen,verwalten> \
    ///       xcodebuild test … -only-testing:Cinevia-iOS-UITests/BarrierefreiheitTests/testAuditServerSeite
    func testAuditServerSeite() throws {
        guard let server = env["FILMHORT_SERVER_SEITE"], let token = env["FILMHORT_SERVER_SEITE_TOKEN"] else {
            throw XCTSkip("FILMHORT_SERVER_SEITE/_TOKEN fehlen (echter Server ab 0.2.0, nicht der Pi)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", token, "-einrichtung-hinweise", "aus",
                               "-steuerung-port", "47883", "-steuerung-token", "audit"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:'"))
            .firstMatch.waitForExistence(timeout: 30), "Mediathek")
        navigiere(["bildschirm": "einstellungen"])
        XCTAssertTrue(element(app, "ueber_app_version").waitForExistence(timeout: 10) || {
            let u = element(app, "ueber_app_version")
            for _ in 0..<8 where !u.exists { app.swipeUp(); Thread.sleep(forTimeInterval: 0.5) }
            return u.exists
        }(), "Ueber mit der App-Version")
        navigiere(["bildschirm": "server_stand"])
        XCTAssertTrue(element(app, "server_version").waitForExistence(timeout: 15), "Server-Stand")
        XCTAssertTrue(element(app, "sicherung_taeglich").waitForExistence(timeout: 10), "Sicherung (Recht verwalten)")
        try pruefe(app, "server_stand")
        // Dateien der Quelle (Recht verwalten): aufgeklappt mit Filter und Zeilen pruefen, dann wieder zu
        let dateien = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'quelle_inhalt:'")).firstMatch
        for _ in 0..<6 where !(dateien.exists && dateien.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.6) }
        if dateien.exists {
            let q = String(dateien.identifier.dropFirst("quelle_inhalt:".count))
            dateien.tap()
            XCTAssertTrue(element(app, "datei:\(q):1").waitForExistence(timeout: 15), "erste Datei")
            try pruefe(app, "server_stand_dateien")
            element(app, "quelle_inhalt:" + q).tap()
            for _ in 0..<6 { app.swipeDown(); Thread.sleep(forTimeInterval: 0.3) }
        }
        let vorschau = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'aufraeumen_vorschau:'")).firstMatch
        for _ in 0..<6 where !(vorschau.exists && vorschau.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.6) }
        guard vorschau.exists else {
            print("SERVERSEITE keine verwaiste Sidecar am Server, Aufraeumen nicht geprueft")
            XCTAssertTrue(offen.isEmpty, "Neue Befunde:\n" + offen.joined(separator: "\n"))
            return
        }
        let quelle = String(vorschau.identifier.dropFirst("aufraeumen_vorschau:".count))
        vorschau.tap()
        let knopf = element(app, "aufraeumen:" + quelle)
        XCTAssertTrue(knopf.waitForExistence(timeout: 15), "Aufraeumen nach der Vorschau")
        print("SERVERSEITE Vorschau: \(element(app, "aufraeumen_text:" + quelle).label)")
        try pruefe(app, "server_stand")
        knopf.tap()
        let ja = element(app, "aufraeumen_bestaetigen")
        XCTAssertTrue(ja.waitForExistence(timeout: 10), "Bestaetigung")
        ja.tap()
        let weg = NSPredicate(format: "exists == false")
        let e = expectation(for: weg, evaluatedWith: element(app, "verwaist:" + quelle))
        wait(for: [e], timeout: 30)
        print("SERVERSEITE nach dem Aufraeumen: \(element(app, "quelle:" + quelle).label)")
        XCTAssertTrue(offen.isEmpty, "Neue Befunde:\n" + offen.joined(separator: "\n"))
    }

    /// Karte "DVD umwandeln" und Auftragsliste gegen werkzeuge/umwandeln-attrappe.py (tit-2005 ist dort eine DVD):
    /// Karte mit Knopf, Karte mit Auftrag (Platz 2, gehalten), Einstellungen > Auftraege mit den DVDs zum Umwandeln,
    /// Serienansicht mit "Staffel fuer dieses Geraet umwandeln", Warteschlange, Umwandler-Einstellungen und das Blatt
    /// "Alle DVDs umwandeln".
    ///
    ///     TEST_RUNNER_FILMHORT_UMWANDELN=http://127.0.0.1:8795 xcodebuild test … -only-testing:Cinevia-iOS-UITests/BarrierefreiheitTests/testAuditUmwandeln
    func testAuditUmwandeln() throws {
        guard let server = env["FILMHORT_UMWANDELN"] else { throw XCTSkip("FILMHORT_UMWANDELN fehlt (umwandeln-attrappe)") }
        var r = URLRequest(url: URL(string: "\(server)/attrappe/zuruecksetzen?halten=1")!)
        r.httpMethod = "POST"
        let zurueck = expectation(description: "zuruecksetzen")
        URLSession.shared.dataTask(with: r) { _, _, _ in zurueck.fulfill() }.resume()
        wait(for: [zurueck], timeout: 10)
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", server, "-server-token", "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", "47883", "-steuerung-token", "audit"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:'"))
            .firstMatch.waitForExistence(timeout: 30), "Mediathek")
        navigiere(["titel_id": "tit-2005"])
        // Die Karte steht unter dem Kopf der Detailseite (Engine 51): rollen, bis ihr Knopf zu sehen ist
        let knopf = element(app, "umwandeln_anlegen")
        for _ in 0..<8 where !(knopf.exists && knopf.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.8) }
        XCTAssertTrue(element(app, "umwandeln_anlegen").waitForExistence(timeout: 10), "Karte mit Knopf")
        try pruefe(app, "umwandeln")
        // Das Audit rollt die Liste; die Zelle mit dem Knopf kann danach ausserhalb liegen
        for _ in 0..<8 where !(knopf.exists && knopf.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.8) }
        for _ in 0..<8 where !(knopf.exists && knopf.isHittable) { app.swipeDown(); Thread.sleep(forTimeInterval: 0.8) }
        knopf.tap()
        XCTAssertTrue(element(app, "umwandeln_stand").waitForExistence(timeout: 10), "Karte mit Auftrag")
        try pruefe(app, "umwandeln-auftrag")
        navigiere(["bildschirm": "auftraege"])
        XCTAssertTrue(element(app, "umzuwandeln").waitForExistence(timeout: 10), "Abschnitt DVDs zum Umwandeln")
        try pruefe(app, "auftraege")
        // Warteschlange und Umwandler-Einstellungen (unter den DVDs) und das Blatt "Alle DVDs umwandeln" (Vorschau)
        let einstellungen = element(app, "umwandler_reihenfolge")
        for _ in 0..<6 where !(einstellungen.exists && einstellungen.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.6) }
        XCTAssertTrue(einstellungen.waitForExistence(timeout: 10), "Umwandler-Einstellungen")
        // Die Auftragsliste steht unter den Einstellungen (Kennung je nach Lauf der Attrappe)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'auftrag:'")).firstMatch
            .waitForExistence(timeout: 10), "Auftragsliste")
        try pruefe(app, "auftraege-umwandler")
        navigiere(["aktivieren": "dvds_einreihen"])
        XCTAssertTrue(element(app, "einreihen_zeile:1").waitForExistence(timeout: 15), "Vorschau Alle DVDs")
        try pruefe(app, "einreihen")
        navigiere(["aktivieren": "einreihen_abbrechen"])
        // Serienansicht mit "Staffel fuer dieses Geraet umwandeln" (Folgen-DVDs der Attrappe: Hafenamt Lindholm S1)
        navigiere(["bildschirm": "mediathek", "suche": "Hafenamt"])
        XCTAssertTrue(element(app, "serie:ser-n-hafenamt-lindholm").waitForExistence(timeout: 20), "Serie")
        navigiere(["aktivieren": "serie:ser-n-hafenamt-lindholm"])
        XCTAssertTrue(element(app, "staffel_umwandeln:1").waitForExistence(timeout: 20), "Knopf Staffel umwandeln")
        try pruefe(app, "serie")
        // Nicht verfuegbare Titel (Engine 11): Detailseite mit Grund und Einstellungen > Nicht abspielbar
        attrappe(server, "/attrappe/weg", ["titel_id": "tit-2001", "grund": "abbild_fehlt"])
        attrappe(server, "/attrappe/weg", ["titel_id": "tit-2003", "grund": "wird_kopiert"])
        navigiere(["bildschirm": "mediathek", "titel_id": "tit-2001"])
        XCTAssertTrue(element(app, "nicht_verfuegbar").waitForExistence(timeout: 15), "Detailseite mit Grund")
        XCTAssertEqual(ansichtDetails("nicht_verfuegbar"), "abbild_fehlt", "Grund auch direkt geoeffnet")
        try pruefe(app, "nicht-verfuegbar")
        navigiere(["bildschirm": "nicht_abspielbar"])
        XCTAssertTrue(element(app, "nicht_abspielbar:tit-2001").waitForExistence(timeout: 15), "Liste Nicht abspielbar")
        try pruefe(app, "nicht-abspielbar")
        attrappe(server, "/attrappe/da", [:])
        XCTAssertTrue(offen.isEmpty, "Neue Befunde:\n" + offen.joined(separator: "\n"))
    }

    /// POST an die Umwandeln-Attrappe (ohne Anmeldung), wartet auf die Antwort
    private func attrappe(_ server: String, _ pfad: String, _ koerper: [String: String]) {
        var r = URLRequest(url: URL(string: server + pfad)!)
        r.httpMethod = "POST"
        r.httpBody = try? JSONSerialization.data(withJSONObject: koerper)
        let fertig = expectation(description: pfad)
        URLSession.shared.dataTask(with: r) { _, _, _ in fertig.fulfill() }.resume()
        wait(for: [fertig], timeout: 10)
    }
}

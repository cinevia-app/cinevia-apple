import XCTest

/// Filterleiste, Metadaten und Altersfreigabe mit der Siri Remote gegen den Demo-Server (werkzeuge/demo-server.sh):
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/FilterTests
@MainActor
final class FilterTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func starte(_ extra: [String] = [], startseite: String = "bibliothek") throws -> XCUIApplication {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", startseite, "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-einrichtung-hinweise", "aus"] + extra
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func fokus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let eigene = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return eigene.exists ? eigene.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    /// Kennungen der Kacheln, die beim Abwaerts-Wandern durch das Raster erscheinen (es erzeugt sie erst beim Rollen)
    func kennungen(_ app: XCUIApplication, schritte: Int = 8) -> Set<String> {
        var s = Set<String>()
        let p = NSPredicate(format: "identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:' OR identifier BEGINSWITH 'weiterschauen:'")
        for _ in 0..<schritte {
            for e in app.descendants(matching: .any).matching(p).allElementsBoundByIndex { s.insert(e.identifier) }
            druecke(app, .down)
        }
        for e in app.descendants(matching: .any).matching(p).allElementsBoundByIndex { s.insert(e.identifier) }
        return s
    }

    @discardableResult
    func druecke(_ app: XCUIApplication, _ taste: XCUIRemote.Button, _ n: Int = 1) -> String {
        for _ in 0..<n {
            remote.press(taste)
            Thread.sleep(forTimeInterval: 0.6)
        }
        let f = fokus(app)
        print("FOKUS nach \(taste.rawValue): \(f)")
        return f
    }

    /// Von der ersten Kachel nach oben in die Filterleiste, nach rechts bis Krimi, OK: nur Krimis; runter ins Raster.
    func testFilterleisteMitFernbedienung() throws {
        let app = try starte()
        // Mediathek geladen; der Kopf mit Suche und Filterleiste kann aus dem Bild gerollt sein (Startfokus im Raster)
        XCTAssertTrue(element(app, "titel:tit-2001").waitForExistence(timeout: 30) || element(app, "genre:alle").exists, "Mediathek")
        Thread.sleep(forTimeInterval: 2)
        var f = fokus(app)
        print("FOKUS Start: \(f)")
        // Engine 51: Sortierung steht im Kopf darueber, die Leiste beginnt mit der Serverwahl
        let leiste = { (k: String) in k.hasPrefix("genre:") || k == "server_wahl_oeffnen" || k == "jahre" }
        for _ in 0..<8 where !leiste(f) { f = druecke(app, .up) }
        XCTAssertTrue(leiste(f), "nach oben in die Filterleiste: \(f)")
        for _ in 0..<16 where f != "genre:krimi" {
            let vorher = f
            f = druecke(app, .right)
            if f == vorher { break }
        }
        XCTAssertEqual(f, "genre:krimi", "nach rechts bis Krimi")
        XCTAssertEqual(druecke(app, .select), "genre:krimi", "Fokus bleibt auf dem gewaehlten Genre")
        XCTAssertTrue(element(app, "titel:tit-2005").waitForExistence(timeout: 10), "Krimi: Faehre")
        XCTAssertFalse(element(app, "titel:tit-2001").exists, "Krimi: keine Uhrmacherin")
        let unten = druecke(app, .down)
        XCTAssertTrue(unten.hasPrefix("titel:") || unten.hasPrefix("serie:"), "runter ins gefilterte Raster: \(unten)")
        // zurueck in die Leiste und den Filter aufheben (zweites OK auf demselben Genre)
        var g = druecke(app, .up)
        for _ in 0..<16 where g != "genre:krimi" {
            let vorher = g
            g = druecke(app, g.hasPrefix("genre:") || g == "server_wahl_oeffnen" || g == "jahre" ? .right : .up)
            if g == vorher { break }
        }
        druecke(app, .select)
        XCTAssertTrue(element(app, "titel:tit-2001").waitForExistence(timeout: 10), "Filter aufgehoben")
        // Ganz rechts "Sonstiges": OK klappt die Einzelgenres auf (filtert nicht), der Fokus bleibt
        var h = fokus(app)
        for _ in 0..<20 where h != "genre:sonstiges" {
            let vorher = h
            h = druecke(app, .right)
            if h == vorher { break }
        }
        XCTAssertEqual(h, "genre:sonstiges", "Sonstiges am Ende der Leiste")
        XCTAssertFalse(element(app, "genre:Q5398426").exists, "zugeklappt: kein Einzelgenre")
        XCTAssertEqual(druecke(app, .select), "genre:sonstiges", "Fokus bleibt auf Sonstiges")
        XCTAssertTrue(element(app, "genre:Q5398426").waitForExistence(timeout: 5), "aufgeklappt: Fernsehserie")
        XCTAssertTrue(element(app, "titel:tit-2001").exists, "Aufklappen filtert nicht")
        XCTAssertEqual(druecke(app, .right), "genre:Q5398426", "rechts daneben das Einzelgenre")
    }

    /// Befund 17: die Knoepfe der Kopf- und Filterleiste waren auf dem Bildschirmfoto des Apple TV weisse Pillen ohne
    /// Text. Prueft je Knopf (Serverwahl, Sortierung, Jahre, Alle Genres, Familie, Krimi mit Fokus) im Bild des Systems
    /// und im eigenen Bildschirmfoto der App (`GET /api/v1/bildschirmfoto`, der Weg aus Befund 17): genug Pixel heben
    /// sich deutlich vom Grund ab (Schrift), ohne Fokus dunkler Grund, mit Fokus heller Grund (`LeistenKnopfStil`).
    func testLeisteMitLesbaremText() async throws {
        let port = 47882, token = "leiste"
        let app = try starte(["-steuerung-port", String(port), "-steuerung-token", token])
        XCTAssertTrue(element(app, "genre:krimi").waitForExistence(timeout: 30), "Filterleiste")
        try await Task.sleep(for: .seconds(2))
        var f = fokus(app)
        // Engine 51: Sortierung steht im Kopf darueber, die Leiste beginnt mit der Serverwahl
        let leiste = { (k: String) in k.hasPrefix("genre:") || k == "server_wahl_oeffnen" || k == "jahre" }
        for _ in 0..<8 where !leiste(f) { f = druecke(app, .up) }
        for _ in 0..<16 where f != "genre:krimi" {
            let vorher = f
            f = druecke(app, .right)
            if f == vorher { break }
        }
        XCTAssertEqual(f, "genre:krimi", "Fokus auf Krimi")
        try await Task.sleep(for: .seconds(1))
        let system = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let anhang = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        anhang.name = "leiste-system"
        anhang.lifetime = .keepAlways
        add(anhang)
        let eigenes = try await Self.bildschirmfoto(port: port, token: token)
        let a2 = XCTAttachment(image: UIImage(cgImage: eigenes))
        a2.name = "leiste-app"
        a2.lifetime = .keepAlways
        add(a2)
        let punkte = app.frame.size
        for id in ["server_wahl_oeffnen", "sortierung", "jahre", "genre:alle", "genre:familie", "genre:krimi"] {
            let e = element(app, id)
            guard e.exists else {
                XCTAssertEqual(id, "server_wahl_oeffnen", "\(id) fehlt")
                continue
            }
            let mitFokus = id == "genre:krimi"
            for (quelle, bild) in [("System", system), ("App", eigenes)] {
                let m = Self.messe(bild, rechteck: e.frame, punkte: punkte)
                print("LEISTE \(quelle) \(id): Grund \(m.grund), Schrift \(m.schrift) von \(m.pixel)")
                XCTAssertGreaterThan(m.pixel, 200, "\(quelle) \(id): Rechteck \(e.frame)")
                XCTAssertGreaterThan(Double(m.schrift) / Double(max(1, m.pixel)), 0.015, "\(quelle) \(id): Text sichtbar")
                if mitFokus {
                    XCTAssertGreaterThan(m.grund, 0.8, "\(quelle) \(id): mit Fokus heller Grund")
                } else {
                    XCTAssertLessThan(m.grund, 0.6, "\(quelle) \(id): ohne Fokus dunkler Grund")
                }
            }
        }
    }

    /// Eigenes Bildschirmfoto der App ueber die Steuerung (Punkte, PNG)
    static func bildschirmfoto(port: Int, token: String) async throws -> CGImage {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/bildschirmfoto")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 30
        let (daten, antwort) = try await URLSession.shared.data(for: r)
        XCTAssertEqual((antwort as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap(UIImage(data: daten)?.cgImage, "PNG der App")
    }

    /// Helligkeit im Rechteck (Punkte, auf das Bild umgerechnet): `grund` = Median (0...1), `schrift` = Pixel, die
    /// mindestens 0,35 davon abweichen. Ein Rand von 18 % je Seite bleibt weg (Rundung, Schatten, Nachbarn).
    static func messe(_ bild: CGImage, rechteck: CGRect, punkte: CGSize) -> (grund: Double, schrift: Int, pixel: Int) {
        let sx = CGFloat(bild.width) / max(1, punkte.width), sy = CGFloat(bild.height) / max(1, punkte.height)
        let r = rechteck.insetBy(dx: rechteck.width * 0.18, dy: rechteck.height * 0.18)
        let px = CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy).integral
            .intersection(CGRect(x: 0, y: 0, width: bild.width, height: bild.height))
        guard px.width > 0, px.height > 0, let teil = bild.cropping(to: px) else { return (0, 0, 0) }
        let w = teil.width, h = teil.height
        var roh = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &roh, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return (0, 0, 0) }
        ctx.draw(teil, in: CGRect(x: 0, y: 0, width: w, height: h))
        var hell = [Double]()
        hell.reserveCapacity(w * h)
        for i in stride(from: 0, to: roh.count, by: 4) {
            hell.append((0.2126 * Double(roh[i]) + 0.7152 * Double(roh[i + 1]) + 0.0722 * Double(roh[i + 2])) / 255)
        }
        let grund = hell.sorted()[hell.count / 2]
        return (grund, hell.filter { abs($0 - grund) >= 0.35 }.count, hell.count)
    }

    /// Weiterschauen: Nordlicht (FSK 12) oben links; OK zeigt die Detailseite mit Metadaten. Eigener Ausgangszustand:
    /// Nordlicht zuletzt gesehen (fruehere Tests im Lauf spielen tit-2001, das stuende sonst vorn).
    func testDetailseiteMitMetadaten() throws {
        if let demo = env["FILMHORT_DEMO"] {
            ServerDaten.demoZuletztGesehen(demo, token: env["FILMHORT_DEMO_TOKEN"] ?? "demo", titel: "tit-2002", position: 2310)
        }
        let app = try starte(startseite: "start")
        let erste = element(app, "weiterschauen:tit-2002")
        XCTAssertTrue(erste.waitForExistence(timeout: 30), "Weiterschauen mit Nordlicht")
        Thread.sleep(forTimeInterval: 2)
        var f = fokus(app)
        // Startseite: Fokus auf Abspielen im Kopf, Weiterschauen darunter
        for _ in 0..<6 where f != "weiterschauen:tit-2002" { f = druecke(app, f.hasPrefix("weiterschauen:") ? .left : .down) }
        XCTAssertEqual(f, "weiterschauen:tit-2002")
        druecke(app, .select)
        XCTAssertTrue(element(app, "meta:fsk").waitForExistence(timeout: 15), "FSK-Plakette")
        for id in ["meta:kopf", "meta:originaltitel", "meta:regie", "meta:besetzung", "meta:inhalt"] {
            XCTAssertTrue(element(app, id).exists, "\(id)")
        }
        let d = fokus(app)
        XCTAssertTrue(d.hasPrefix("weiter:") || d.hasPrefix("abspielen:"), "Fokus auf Weiterschauen/Abspielen trotz Kopf: \(d)")
    }

    /// Bis FSK 12: 16, 18 und der Titel ohne FSK fehlen, auch in Weiterschauen (Halbmond-7, FSK 16).
    func testAltersfreigabe() throws {
        let app = try starte(["-app.altersfreigabe", "12", "-altersfreigabe-pin", "4711"], startseite: "start")
        XCTAssertTrue(element(app, "weiterschauen:tit-2002").waitForExistence(timeout: 30), "Weiterschauen mit Nordlicht (FSK 12)")
        Thread.sleep(forTimeInterval: 2)
        let gesehen = kennungen(app)
        print("ALTERSFREIGABE gesehen: \(gesehen.sorted())")
        XCTAssertTrue(gesehen.contains("titel:tit-2002"), "FSK 12 im Raster")
        for id in ["titel:tit-2004", "titel:tit-2005", "titel:tit-2009", "weiterschauen:tit-2004"] {
            XCTAssertFalse(gesehen.contains(id), "\(id) ausgeblendet")
        }
    }
}

import XCTest

/// Poster mit Herkunft und Bildnachweis (Auftrag Engine 39, Server-Sitzung 60): ein Poster, das kein Plakat ist
/// (`poster_herkunft` `kandidat` oder `vorschaubild`), liegt ganz sichtbar in der Kachel und im Kopf der Detailseite
/// statt hochkant beschnitten; `poster_nachweis` steht als Bildnachweis (Urheber, Lizenz, Seite) auf der Detailseite
/// und in der Zuordnung.
///
/// Laeuft gegen den Demo-Server mit `DEMO_POSTER_HERKUNFT=1` (Beispielserver ab 220baa8, `demo-poster.py --herkunft`):
/// tit-2006 Kandidatenbild 500x194 freigestellt mit vollem Nachweis, tit-2003 Kandidatenbild 500x281 mit Nachweis ohne
/// Angaben, alle anderen Plakate (`abgleich`). Seit dem Beispielserver fa8a8ae (Server-Sitzung 64) auch ohne Attrappe:
/// tit-2004 mit einem Bild aus dem Film 640x360 (`vorschaubild`, Nachweis `umwandler`: "Bild aus dem Film", deckend
/// von Rand zu Rand wie tit-2003), tit-2005 ohne Poster mit `poster_grund` `bild_foto` (Platzhalter, der Grund nur in
/// `ansicht_lesen`).
///
/// Geprueft wird mit Zahlen aus `ansicht_lesen`: die App meldet je eingepasstem Bild, wie gross es in welchem Rahmen
/// liegt ("kandidat eingepasst 234×91 in 250×375 pt"). Ganz sichtbar heisst: das Bild ist nicht groesser als der Rahmen
/// und hat das Seitenverhaeltnis der Pixel (beschnitten haette es 2:3).
///
///     DEMO_POSTER_HERKUNFT=1 DEMO_PORT=8788 werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_POSTER_SERVER=http://127.0.0.1:8788 TEST_RUNNER_FILMHORT_TOKEN=demo \
///     xcodebuild test … -only-testing:<Ziel>/PosterHerkunftTests
@MainActor
final class PosterHerkunftTests: XCTestCase {
    let port = 47_913
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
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

    func elemente() async throws -> [[String: Any]] {
        (try await steuerung("GET", "/ansicht"))["elemente"] as? [[String: Any]] ?? []
    }

    /// `details` eines Elements, sobald `bedingung` gilt (nil nach der Frist: das Element fehlt oder passt nicht)
    func details(_ id: String, sekunden: Int = 30, _ bedingung: @escaping (String) -> Bool = { _ in true }) async throws -> String? {
        var letzte: String?
        for _ in 0..<(sekunden * 2) {
            for e in try await elemente() where e["id"] as? String == id {
                let d = e["details"] as? String ?? ""
                letzte = d
                if bedingung(d) { return d }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        let stand = (try? await steuerung("GET", "/ansicht")) ?? [:]
        print("POSTER \(id) zuletzt: \(letzte ?? "fehlt") · Ansicht \(stand.filter { $0.key != "elemente" }) · "
              + "\((stand["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.prefix(30))")
        return nil
    }

    func text(_ id: String) async throws -> String? {
        try await elemente().first { $0["id"] as? String == id }?["text"] as? String
    }

    /// "… kandidat eingepasst 234×91 in 250×375 pt …" -> Herkunft, Bild und Rahmen in Punkten
    static func einpassung(_ s: String) -> (herkunft: String, bild: CGSize, rahmen: CGSize)? {
        guard let m = s.firstMatch(of: /([a-z_]+) eingepasst (\d+)×(\d+) in (\d+)×(\d+) pt/),
              let b = Double(m.2), let h = Double(m.3), let rb = Double(m.4), let rh = Double(m.5) else { return nil }
        return (String(m.1), CGSize(width: b, height: h), CGSize(width: rb, height: rh))
    }

    /// Ganz sichtbar: im Rahmen, Seitenverhaeltnis der Pixel (auf 4 %, die App meldet ganze Punkte), mit Rand oben und unten
    func pruefeEingepasst(_ s: String, herkunft: String, pixel: CGSize, platte: Bool, _ wo: String) {
        guard let e = Self.einpassung(s) else { return XCTFail("\(wo): keine Einpassung in \"\(s)\"") }
        print("POSTER \(wo): \(s)")
        XCTAssertEqual(e.herkunft, herkunft, wo)
        XCTAssertGreaterThan(e.bild.width, 20, "\(wo): Bild hat eine Breite")
        XCTAssertGreaterThan(e.rahmen.width, 20, "\(wo): Rahmen gemeldet")
        XCTAssertLessThanOrEqual(e.bild.width, e.rahmen.width + 1, "\(wo): nicht breiter als die Kachel")
        XCTAssertLessThanOrEqual(e.bild.height, e.rahmen.height + 1, "\(wo): nicht hoeher als die Kachel")
        XCTAssertEqual(e.rahmen.width / e.rahmen.height, 2.0 / 3.0, accuracy: 0.03, "\(wo): Kachel bleibt 2:3")
        XCTAssertEqual(e.bild.width / e.bild.height, pixel.width / pixel.height, accuracy: pixel.width / pixel.height * 0.04,
                       "\(wo): Seitenverhaeltnis des Bildes, also unbeschnitten")
        XCTAssertLessThan(e.bild.height, e.rahmen.height * 0.6, "\(wo): Querformat mit Rand oben und unten")
        // Freigestellt liegt das Bild auf einer hellen Platte mit 8 pt Rand, sonst reicht es von Rand zu Rand
        XCTAssertEqual(e.bild.width, e.rahmen.width - (platte ? 16 : 0), accuracy: 2, "\(wo): Breite \(platte ? "mit Platte" : "von Rand zu Rand")")
    }

    /// Detailseite ueber die Steuerung oeffnen und warten, bis sie steht (`pfad` endet auf den Titel)
    func oeffne(_ titel: String) async throws {
        var letzte: [String: Any] = [:]
        for versuch in 0..<5 {
            try await steuerung("POST", "/ansicht", ["bildschirm": "mediathek"])
            letzte = try await steuerung("POST", "/ansicht", ["titel_id": titel])
            for _ in 0..<10 {
                let a = try await steuerung("GET", "/ansicht")
                if (a["pfad"] as? [String])?.last == "titel:\(titel)" { return }
                letzte = a
                try await Task.sleep(for: .milliseconds(300))
            }
            print("POSTER oeffne \(titel) Versuch \(versuch + 1): \(letzte.filter { $0.key != "elemente" })")
        }
        XCTFail("Detailseite \(titel) nicht geoeffnet: \(letzte.filter { $0.key != "elemente" })")
    }

    func testPosterMitHerkunftUndNachweis() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let posterServer = env["FILMHORT_POSTER_SERVER"], let serverToken = env["FILMHORT_TOKEN"] else {
            throw XCTSkip("FILMHORT_POSTER_SERVER und FILMHORT_TOKEN fehlen (DEMO_POSTER_HERKUNFT=1 werkzeuge/demo-server.sh)")
        }
        // Eigener Demo-Server: tit-2006 steht dort auf Vorschlag mit der Kennung seines Kandidaten (andere Tests
        // bestaetigen tit-2006 nur am gemeinsamen Demo-Server auf 8799)
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", posterServer, "-server-token", serverToken, "-server-rechte", "lesen,abspielen,steuern,pflegen",
                               "-einrichtung-hinweise", "aus", "-steuerung-port", String(port), "-steuerung-token", token]
        app.launch()

        // 1. Kachel: Suche nach dem Titel mit Kandidatenbild, die Kachel meldet das eingepasste Bild
        var da = false
        for _ in 0..<40 where !da {
            da = (try? await elemente())?.contains { ($0["id"] as? String)?.hasPrefix("titel:") ?? false } ?? false
            if !da { try await Task.sleep(for: .seconds(1)) }
        }
        XCTAssertTrue(da, "Mediathek mit Kacheln")
        try await steuerung("POST", "/ansicht", ["suche": "Kupfergarten"])
        let kachel = try await details("poster_eingepasst") { $0.contains("tit-2006 kandidat eingepasst") && !$0.contains("tit-2006 kandidat eingepasst 0×0") }
        let zeile = try XCTUnwrap(kachel, "Kachel tit-2006 meldet ein eingepasstes Bild").split(separator: "; ").first { $0.hasPrefix("tit-2006 ") }
        pruefeEingepasst(String(zeile ?? ""), herkunft: "kandidat", pixel: CGSize(width: 500, height: 194), platte: true, "Kachel tit-2006")
        // der zweite Kupfergarten (tit-2008) hat ein Plakat: nicht in der Liste der eingepassten
        XCTAssertFalse(kachel?.contains("tit-2008") ?? true, "Plakat fuellt die Kachel wie bisher")
        try await steuerung("POST", "/ansicht", ["suche": ""])

        // 2. Detailseite mit Kandidatenbild: eingepasst, Bildnachweis mit Urheber, Lizenz und Seite, auch in der Zuordnung
        try await oeffne("tit-2006")
        let p6 = try await details("poster") { $0.contains("eingepasst") && !$0.contains("eingepasst 0×0") }
        XCTAssertTrue(try XCTUnwrap(p6, "Poster tit-2006 eingepasst").contains("da (500×194 px)"), "Bild in ganzer Aufloesung: \(p6 ?? "")")
        pruefeEingepasst(p6 ?? "", herkunft: "kandidat", pixel: CGSize(width: 500, height: 194), platte: true, "Detail tit-2006")
        let n6 = try await details("bildnachweis") { !$0.isEmpty }
        XCTAssertEqual(n6, "herkunft kandidat · quelle commons · urheber Mara Beispiel · lizenz CC BY-SA 4.0 · "
                       + "lizenz_url https://creativecommons.org/licenses/by-sa/4.0 · "
                       + "seite https://commons.wikimedia.org/wiki/File:Kupfergarten%20Schriftzug.png")
        let t6 = try await text("bildnachweis") ?? ""
        for teil in ["Mara Beispiel", "CC BY-SA 4.0", "Wikimedia Commons"] { XCTAssertTrue(t6.contains(teil), "Bildnachweis nennt \(teil): \(t6)") }
        let z6 = try await details("bildnachweis_zuordnung", sekunden: 20) { !$0.isEmpty }
        XCTAssertEqual(z6, "commons.wikimedia.org/wiki/File:Kupfergarten Schriftzug.png", "Seite des Bildes lesbar in der Zuordnung")
        // sichtbar: der Kopf steht oben auf der Seite
        let zeileImBild = app.descendants(matching: .any).matching(identifier: "bildnachweis").firstMatch
        XCTAssertTrue(zeileImBild.waitForExistence(timeout: 10), "Bildnachweis im Kopf der Detailseite")
        XCTAssertTrue(zeileImBild.label.contains("Mara Beispiel") && zeileImBild.label.contains("Kupfergarten Schriftzug.png"),
                      "VoiceOver liest Urheber und Seite: \(zeileImBild.label)")

        // 3. Kandidatenbild, deckend, Nachweis ohne Angaben: von Rand zu Rand, Hinweis auf Commons, keine Seite
        try await oeffne("tit-2003")
        let p3 = try await details("poster") { $0.contains("eingepasst") && !$0.contains("eingepasst 0×0") }
        pruefeEingepasst(try XCTUnwrap(p3, "Poster tit-2003 eingepasst"), herkunft: "kandidat", pixel: CGSize(width: 500, height: 281),
                         platte: false, "Detail tit-2003")
        let n3 = try await details("bildnachweis") { !$0.isEmpty }
        XCTAssertEqual(n3, "herkunft kandidat · quelle commons")
        let t3 = try await text("bildnachweis") ?? ""
        XCTAssertTrue(t3.contains("Wikimedia Commons"), "ohne Angaben nennt der Nachweis die Quelle: \(t3)")

        // 4. Plakat aus dem Abgleich: fuellt den Rahmen wie bisher, kein Nachweis ohne Angabe des Servers
        try await oeffne("tit-2001")
        let p1 = try await details("poster") { $0.hasPrefix("da (") }
        XCTAssertTrue(try XCTUnwrap(p1, "Poster tit-2001 geladen").hasSuffix("herkunft abgleich"), "Plakat: \(p1 ?? "")")
        XCTAssertFalse(p1?.contains("eingepasst") ?? true)
        let keinNachweis1 = try await elemente().contains { $0["id"] as? String == "bildnachweis" }
        XCTAssertFalse(keinNachweis1, "kein Bildnachweis ohne poster_nachweis")

        // 5. Bild aus dem Film (vorschaubild, Beispielserver fa8a8ae): eingepasst ohne Platte, Nachweis "Bild aus dem Film"
        try await oeffne("tit-2004")
        let p4 = try await details("poster") { $0.contains("eingepasst") && !$0.contains("eingepasst 0×0") }
        // iOS verkleinert auf Kachelgroesse (630×354), tvOS nicht: nur das Querformat 16:9 zaehlt
        let px4 = try XCTUnwrap(p4, "Poster tit-2004 eingepasst").firstMatch(of: /da \((\d+)×(\d+) px\)/)
        let seiten4 = (Double(px4?.1 ?? "0") ?? 0) / max(1, Double(px4?.2 ?? "1") ?? 1)
        XCTAssertEqual(seiten4, 16.0 / 9.0, accuracy: 0.03, "Bild aus dem Film quer: \(p4 ?? "")")
        pruefeEingepasst(p4 ?? "", herkunft: "vorschaubild", pixel: CGSize(width: 640, height: 360), platte: false, "Detail tit-2004")
        let n4 = try await details("bildnachweis") { !$0.isEmpty }
        XCTAssertEqual(n4, "herkunft vorschaubild · quelle umwandler")
        let t4 = try await text("bildnachweis") ?? ""
        XCTAssertTrue(["Bild aus dem Film", "Image from the film"].contains(t4), "Nachweis des Umwandlers: \(t4)")

        // 6. Kein Poster, Grund vom Server (poster_grund): Platzhalter, kein Nachweis, der Grund steht in der Ansicht
        try await oeffne("tit-2005")
        // Auch wenn auf der Platte noch ein Plakat liegt (gemeinsame Server-ID der Demo-Server: tit-2005 hat dort eins),
        // fragt die App nach und zeigt den Platzhalter
        let p5 = try await details("poster") { $0.contains("grund ") && !$0.hasPrefix("da (") }
        XCTAssertTrue(try XCTUnwrap(p5, "Poster tit-2005 mit Grund, ohne Bild").hasSuffix("grund bild_foto"), "poster_grund: \(p5 ?? "")")
        let keinNachweis5 = try await elemente().contains { $0["id"] as? String == "bildnachweis" }
        XCTAssertFalse(keinNachweis5, "kein Bildnachweis ohne Poster")
    }
}

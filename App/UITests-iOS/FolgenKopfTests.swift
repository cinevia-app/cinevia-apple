import XCTest

/// Langer Folgentitel auf dem iPhone (Auftrag Engine 31, Punkt 3): Die Detailseite einer Folge zeigt in der Leiste den
/// Folgentitel als Ueberschrift und "Serie · S01E02" darunter, statt "Hafenamt Lindholm S01E02 (2022)" gekuerzt ohne
/// Folgentitel. Dasselbe im Kopf der Bedienleiste des Players und in `ansicht_lesen` (`titel`, Element
/// `kopf_unterzeile`). Ein Film behaelt eine Zeile. Gegen den Demo-Server (Hafenamt Lindholm S01E02 "Ebbe").
/// Texte kommen aus `ansicht_lesen`, also auch mit `-testLanguage en` (englischer Folgentitel aus den Metadaten).
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS \
///       -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/FolgenKopfTests
@MainActor
final class FolgenKopfTests: XCTestCase {
    let port = 47_911
    let token = "t"
    var env: [String: String] { ProcessInfo.processInfo.environment }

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

    func starte() throws -> XCUIApplication {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token]
        app.launch()
        let kachel = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'titel:' OR identifier BEGINSWITH 'serie:'")).firstMatch
        XCTAssertTrue(kachel.waitForExistence(timeout: 40), "Mediathek mit Kacheln")
        return app
    }

    static func unterzeile(_ a: [String: Any]) -> String? {
        ((a["elemente"] as? [[String: Any]]) ?? []).first { $0["id"] as? String == "kopf_unterzeile" }?["text"] as? String
    }

    /// Ein Text einer Navigationsleiste mit genau diesem Inhalt (iPad: Seitenleiste und Detail haben je eine Leiste)
    func imKopf(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.navigationBars.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    func testFolgentitelImKopf() async throws {
        let app = try starte()
        let fenster = app.windows.firstMatch.frame
        try await steuerung("POST", "/ansicht", ["titel_id": "tit-2102"])
        XCTAssertTrue(element(app, "meta:folge").waitForExistence(timeout: 20), "Detailseite der Folge")
        let a = try await steuerung("GET", "/ansicht")
        let titel = try XCTUnwrap(a["titel"] as? String, "titel in ansicht_lesen")
        let unter = try XCTUnwrap(Self.unterzeile(a), "kopf_unterzeile in ansicht_lesen: \(a["elemente"] ?? "")")
        print("FOLGENKOPF Detailseite: titel=\(titel) unterzeile=\(unter) fenster=\(fenster.width)x\(fenster.height)")
        XCTAssertFalse(titel.contains("S01E02"), "Ueberschrift ist der Folgentitel, nicht \(titel)")
        XCTAssertFalse(titel.contains("Hafenamt"), "Ueberschrift ohne Serienname: \(titel)")
        XCTAssertEqual(unter, "Hafenamt Lindholm · S01E02", "Unterzeile")

        let t = imKopf(app, titel)
        let u = imKopf(app, unter)
        XCTAssertTrue(t.waitForExistence(timeout: 5), "Folgentitel in der Navigationsleiste")
        XCTAssertTrue(u.exists, "Serie und Folge in der Navigationsleiste")
        print("FOLGENKOPF Leiste: titel \(t.frame) unterzeile \(u.frame)")
        for (name, e) in [("Folgentitel", t), ("Unterzeile", u)] {
            XCTAssertGreaterThanOrEqual(e.frame.minX, fenster.minX, "\(name) links im Fenster")
            XCTAssertLessThanOrEqual(e.frame.maxX, fenster.maxX, "\(name) rechts im Fenster")
            XCTAssertGreaterThan(e.frame.width, 0, "\(name) sichtbar")
        }
        XCTAssertLessThan(t.frame.minY, u.frame.minY, "Unterzeile unter dem Folgentitel")

        // Ein Film: eine Zeile wie bisher, keine Unterzeile
        try await steuerung("POST", "/ansicht", ["titel_id": "tit-2001"])
        XCTAssertTrue(element(app, "meta:kopf").waitForExistence(timeout: 20), "Detailseite des Films")
        try await Task.sleep(for: .seconds(1))
        let film = try await steuerung("GET", "/ansicht")
        print("FOLGENKOPF Film: titel=\(film["titel"] ?? "")")
        XCTAssertNil(Self.unterzeile(film), "Film ohne Unterzeile")
        XCTAssertTrue((film["titel"] as? String)?.isEmpty == false, "Film mit Titel")
    }

    func testFolgentitelImPlayer() async throws {
        let app = try starte()
        try await steuerung("POST", "/wiedergabe", ["titel_id": "tit-2102"])
        try await steuerung("POST", "/ansicht", ["einblenden": "bedienung"])
        let kopf = element(app, "wiedergabe_titel")
        XCTAssertTrue(kopf.waitForExistence(timeout: 30), "Kopf der Bedienleiste")
        // Den Titel holt die App nach dem Start vom Server
        var a: [String: Any] = [:]
        for _ in 0..<20 {
            a = try await steuerung("GET", "/ansicht")
            if Self.unterzeile(a) != nil { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let titel = try XCTUnwrap(a["titel"] as? String, "titel der Wiedergabe")
        let unter = try XCTUnwrap(Self.unterzeile(a), "kopf_unterzeile der Wiedergabe")
        try await steuerung("POST", "/ansicht", ["einblenden": "bedienung"])
        print("FOLGENKOPF Player: titel=\(titel) unterzeile=\(unter) label=\(kopf.label)")
        XCTAssertEqual(unter, "Hafenamt Lindholm · S01E02", "Unterzeile im Player")
        XCTAssertFalse(titel.contains("S01E02"), "Folgentitel im Player: \(titel)")
        XCTAssertTrue(kopf.label.contains(titel), "VoiceOver liest den Folgentitel: \(kopf.label)")
        XCTAssertTrue(kopf.label.contains(unter), "VoiceOver liest Serie und Folge: \(kopf.label)")
    }
}

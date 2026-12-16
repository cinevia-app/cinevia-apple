import XCTest

/// Pfeile im Player (Siri Remote): Mit sichtbarer Bedienleiste bewegen Pfeile den Fokus zwischen den Knoepfen, mit
/// offener Spurenliste in die Liste hinein; ohne Leiste spult die Touchflaeche (SpulenTests). Medium wie SpulenTests
/// (build/spulen/lang.mkv, 5 Minuten mit Kapiteln).
///
///     TEST_RUNNER_FILMHORT_SPULMEDIUM=$PWD/build/spulen/lang.mkv xcodebuild test … -only-testing:Cinevia-tvOS-UITests/PlayerFokusTests
@MainActor
final class PlayerFokusTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_897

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
        return eigene.exists ? eigene.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    func drueck(_ app: XCUIApplication, _ taste: XCUIRemote.Button) -> String {
        remote.press(taste)
        Thread.sleep(forTimeInterval: 0.6)
        return fokus(app)
    }

    func starte() throws -> XCUIApplication {
        guard let medium = env["FILMHORT_SPULMEDIUM"] else { throw XCTSkip("FILMHORT_SPULMEDIUM fehlt (build/spulen/lang.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-oeffnen", medium, "-steuerung-port", String(port), "-steuerung-token", "t", "-einrichtung-hinweise", "aus"]
        app.launch()
        XCTAssertTrue(element(app, "zurueck").waitForExistence(timeout: 30), "Wiedergabe")
        return app
    }

    /// Fokus mit Pfeilen auf ein Element bringen (hoechstens `max` Druecke)
    @discardableResult
    func fokussiere(_ app: XCUIApplication, _ ziel: String, mit tasten: [XCUIRemote.Button], max: Int = 12) -> [String] {
        var weg = [fokus(app)]
        var n = 0
        while weg.last != ziel, n < max {
            weg.append(drueck(app, tasten[n % tasten.count]))
            n += 1
        }
        return weg
    }

    /// Pause: Leiste bleibt stehen, Pfeile wandern zwischen den Knoepfen (Kopfzeile und Transportreihe)
    func testPfeileInDerBedienleiste() throws {
        let app = try starte()
        Thread.sleep(forTimeInterval: 1)
        remote.press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        let f0 = fokus(app)
        print("PLAYERFOKUS nach Pause: \(f0)")
        XCTAssertFalse(f0.isEmpty, "ein Knopf hat den Fokus")
        // Runter in die Transportreihe, dann rechts bis +60
        let runter = drueck(app, .down)
        print("PLAYERFOKUS runter: \(runter)")
        XCTAssertTrue(runter.hasPrefix("spulen") || runter == "abspielen_pause", "runter in die Transportreihe: \(runter)")
        let links = fokussiere(app, "spulen-60", mit: [.left], max: 5)
        print("PLAYERFOKUS links: \(links)")
        XCTAssertEqual(links.last, "spulen-60", "links bis -60: \(links)")
        let rechts = (0..<4).map { _ in drueck(app, .right) }
        print("PLAYERFOKUS rechts: \(rechts)")
        XCTAssertEqual(rechts, ["spulen-10", "abspielen_pause", "spulen+10", "spulen+60"], "rechts durch die Transportreihe")
        // Hoch in die Kopfzeile, dort links bis Zurueck
        let hoch = fokussiere(app, "zurueck", mit: [.up, .left, .left, .left, .left, .left, .left], max: 10)
        print("PLAYERFOKUS hoch: \(hoch)")
        XCTAssertEqual(hoch.last, "zurueck", "hoch und links bis Zurueck: \(hoch)")
    }

    /// Spurenliste: Knopf spuren, Klick, runter in die Liste
    func testPfeileInDerSpurenliste() throws {
        let app = try starte()
        Thread.sleep(forTimeInterval: 1)
        remote.press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        let hin = fokussiere(app, "spuren", mit: [.up, .right, .right, .right, .right, .right, .right], max: 10)
        print("PLAYERFOKUS zu spuren: \(hin)")
        XCTAssertEqual(hin.last, "spuren")
        remote.press(.select)
        XCTAssertTrue(element(app, "spur:1").waitForExistence(timeout: 5), "Spurenliste")
        Thread.sleep(forTimeInterval: 0.6)
        let rein = fokus(app)
        print("PLAYERFOKUS in der Liste: \(rein)")
        XCTAssertTrue(rein.hasPrefix("spur:"), "Fokus in der Spurenliste: \(rein)")
        let weiter = drueck(app, .down)
        print("PLAYERFOKUS weiter: \(weiter)")
        XCTAssertNotEqual(weiter, rein, "runter bewegt den Fokus in der Liste")
        let zurueck = drueck(app, .up)
        print("PLAYERFOKUS wieder hoch: \(zurueck)")
        XCTAssertEqual(zurueck, rein, "hoch zurueck zur Spur")
        remote.press(.menu)
        XCTAssertTrue(element(app, "spur:1").waitForNonExistence(timeout: 5), "Menue schliesst die Liste")
        XCTAssertTrue(element(app, "zurueck").exists, "Wiedergabe bleibt offen")
    }

    /// Ohne Leiste: die Touchflaeche hat den Fokus; hoch holt die Leiste, danach liegt der Fokus auf einem Knopf
    func testOhneLeisteUndZurueck() throws {
        let app = try starte()
        XCTAssertTrue(element(app, "zurueck").waitForNonExistence(timeout: 15), "Leiste blendet aus")
        Thread.sleep(forTimeInterval: 0.5)
        let ohne = fokus(app)
        print("PLAYERFOKUS ohne Leiste: \(ohne)")
        remote.press(.up)
        XCTAssertTrue(element(app, "zurueck").waitForExistence(timeout: 3), "hoch holt die Leiste")
        Thread.sleep(forTimeInterval: 0.8)
        let f = fokus(app)
        print("PLAYERFOKUS nach hoch: \(f)")
        XCTAssertFalse(f.isEmpty, "Knopf mit Fokus")
        let r = drueck(app, .right)
        print("PLAYERFOKUS rechts: \(r)")
        XCTAssertNotEqual(r, f, "rechts bewegt den Fokus")
    }
}

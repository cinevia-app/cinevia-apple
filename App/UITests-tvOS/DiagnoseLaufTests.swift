import XCTest

/// Messlauf ohne Menschen (Auftrag Engine 53, DiagnoseLauf.swift): Start nur mit Startargumenten, die App spielt den Titel
/// die Dauer lang, kehrt zum Startbildschirm zurueck und schreibt `Documents/Diagnose/letzter-lauf.json`, das Protokoll
/// (JSON Lines) und Bilder. Gegen den Demo-Server (werkzeuge/demo-server.sh, tit-2001 ist 10 s lang):
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/DiagnoseLaufTests
///
/// Die Dateien liest der Test im Simulator aus dem Container der App (Geschwister des eigenen Containers); am Geraet
/// holt sie `werkzeuge/geraet-messen.sh`.
@MainActor
final class DiagnoseLaufTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testAbspielenMitProtokollUndZurueckZumStart() throws {
        guard let demo = env["FILMHORT_DEMO"] else { throw XCTSkip("FILMHORT_DEMO fehlt (Demo-Server)") }
        let beginn = Date()
        let app = XCUIApplication()
        // Kein -einrichtung-hinweise/-profilwahl: der Messlauf schaltet die Startkarten selbst ab
        app.launchArguments = ["-server", demo, "-server-token", env["FILMHORT_DEMO_TOKEN"] ?? "demo", "-messwerte",
                               "-diag.abspielen", "tit-2001", "-diag.dauer", "5", "-diag.protokoll", "1", "-diag.bilder", "2",
                               "-app.hls_abbild", "NO"]
        app.launch()
        // Wiedergabe laeuft (Tafel der Messwerte), danach Startbildschirm
        XCTAssertTrue(element(app, "wiedergabe_messwerte").waitForExistence(timeout: 40), "Wiedergabe startet ohne Eingabe")
        XCTAssertTrue(element(app, "start_abspielen").waitForExistence(timeout: 40), "nach der Dauer zurueck auf Start")
        XCTAssertFalse(element(app, "wiedergabe_messwerte").exists, "Wiedergabe beendet")

        // Die Zusammenfassung folgt dem Startbildschirm (letztes Bild, dann Datei): bis 20 s warten
        var gefunden: URL?
        for _ in 0..<40 where gefunden == nil {
            gefunden = try diagnoseOrdner(seit: beginn)
            if gefunden == nil { Thread.sleep(forTimeInterval: 0.5) }
        }
        let ordner = try XCTUnwrap(gefunden, "fertiges letzter-lauf.json im Container der App")
        let z = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: ordner.appendingPathComponent("letzter-lauf.json"))) as? [String: Any])
        print("LETZTER-LAUF \(z)")
        XCTAssertEqual(z["ergebnis"] as? String, "ok")
        XCTAssertEqual(z["titel_id"] as? String, "tit-2001")
        XCTAssertEqual(z["weg"] as? String, "eigene")
        XCTAssertEqual(z["weg_grund"] as? String, "app.hls_abbild aus")
        XCTAssertGreaterThanOrEqual(z["sekunden"] as? Int ?? 0, 2, "Messsekunden")
        XCTAssertNotNil(z["vorsprung_bild_s"] as? [String: Any])
        XCTAssertEqual(z["app_zustand_beim_start"] as? String, "aktiv")
        XCTAssertEqual(z["phase"] as? String, "fertig")
        XCTAssertGreaterThanOrEqual(z["bilder"] as? Int ?? 0, 2)

        let name = try XCTUnwrap(z["protokoll"] as? String)
        let zeilen = try String(contentsOf: ordner.appendingPathComponent(name), encoding: .utf8).split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        XCTAssertEqual(zeilen.first?["art"] as? String, "kopf", "Kopf zuerst")
        XCTAssertNotNil(zeilen.first?["konfiguration"] as? String)
        XCTAssertEqual(zeilen.last?["art"] as? String, "zusammenfassung", "Zusammenfassung zuletzt")
        let ereignisse = Set(zeilen.compactMap { $0["ereignis"] as? String })
        for e in ["phase", "start", "aushandeln", "weg", "ende", "seite", "bild"] { XCTAssertTrue(ereignisse.contains(e), "Ereignis \(e)") }
        XCTAssertGreaterThanOrEqual(zeilen.filter { $0["art"] as? String == "messwerte" }.count, 2)
        let bilder = try FileManager.default.contentsOfDirectory(atPath: ordner.appendingPathComponent("bilder").path)
        XCTAssertFalse(bilder.filter { $0.hasSuffix(".jpg") }.isEmpty)
    }

    /// Diagnose-Ordner der App im Simulator: unter den Geschwistern des eigenen Containers der mit dem neuesten
    /// `letzter-lauf.json` (geschrieben nach `seit`)
    func diagnoseOrdner(seit: Date) throws -> URL? {
        let fm = FileManager.default
        let eigener = URL(fileURLWithPath: NSHomeDirectory())
        let alle = (try? fm.contentsOfDirectory(at: eigener.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        var beste: (URL, Date)?
        for c in alle {
            for teil in ["Documents/Diagnose", "Library/Caches/Diagnose"] {
                let o = c.appendingPathComponent(teil)
                let d = o.appendingPathComponent("letzter-lauf.json")
                guard let a = try? fm.attributesOfItem(atPath: d.path), let m = a[.modificationDate] as? Date, m >= seit else { continue }
                // Nur ein fertiger Lauf zaehlt
                guard let z = try? JSONSerialization.jsonObject(with: Data(contentsOf: d)) as? [String: Any],
                      z["ergebnis"] as? String != "laeuft" else { continue }
                if beste == nil || m > beste!.1 { beste = (o, m) }
            }
        }
        return beste?.0
    }
}

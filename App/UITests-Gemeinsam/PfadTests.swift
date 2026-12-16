import XCTest

/// Der Pfad bleibt auf einer eben geoeffneten Detailseite, auch wenn die App beim Start merkt, dass das zuletzt gemerkte
/// Profil nicht das ist, das der Server fuer dieses Geraet fuehrt (Auftrag Engine 41, Punkt 2; docs/offen.md 1s). Vorher
/// leerte der Abgleich (`Oberflaeche.profilGewechselt`, nachrangig nach dem Start) die Listen und setzte den Pfad auf
/// die Mediathek zurueck: eine Detailseite, die die Wiederherstellung, ein Link oder die Steuerung in diesem Start
/// geoeffnet hatte, war wieder weg (`ansicht_navigieren titel_id` "ging verloren", 1q (7)).
///
/// Stellt das aktive Profil des Demo-Tokens um und am Ende zurueck; nur gegen den Demo-Server.
///
///     werkzeuge/demo-server.sh --hintergrund
///     TEST_RUNNER_FILMHORT_DEMO=http://127.0.0.1:8799 TEST_RUNNER_FILMHORT_DEMO_TOKEN=demo xcodebuild test … \
///       -only-testing:Cinevia-tvOS-UITests/PfadTests
@MainActor
final class PfadTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47898
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    @discardableResult
    func steuerung(_ methode: String, _ pfad: String, _ koerper: [String: Any]? = nil, versuche: Int = 20) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1\(pfad)")!, timeoutInterval: 60)
        r.httpMethod = methode
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let koerper {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
        }
        var letzter = ""
        for _ in 0..<versuche {
            do {
                let (d, _) = try await URLSession.shared.data(for: r)
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                letzter = "\(error)"
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        XCTFail("Steuerung nicht erreichbar: \(letzter)")
        return [:]
    }

    func server(_ adresse: String, _ serverToken: String, _ methode: String, _ pfad: String, _ koerper: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: adresse + "/api/v1" + pfad)!, timeoutInterval: 15)
        r.httpMethod = methode
        r.setValue("Bearer \(serverToken)", forHTTPHeaderField: "Authorization")
        if let koerper {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: koerper)
        }
        let (d, _) = try await URLSession.shared.data(for: r)
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    /// Antwortet auf dem Port schon eine andere Instanz, redet der Test mit ihr statt mit der eben gestarteten App: der
    /// Simulator teilt das Loopback des Macs, und eine Mac-App mit demselben Steuerungs-Port (etwa aus
    /// `werkzeuge/hinweise-pruefen.py`, auf einer Detailseite) meldete `titel` statt `mediathek` (docs/offen.md 1w (1)).
    func fremdeInstanz() async -> String? {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/diagnose")!, timeoutInterval: 3)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (d, _) = try? await URLSession.shared.data(for: r) else { return nil }
        let j = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        let geraet = (j["feedback_anhang"] as? String ?? "").split(separator: "\n").first { $0.hasPrefix("Gerät:") }
        return geraet.map(String.init) ?? "unbekannt"
    }

    func starte(_ adresse: String, _ serverToken: String) async throws -> XCUIApplication {
        // Vor dem Start darf niemand auf dem Port antworten (die eigene Instanz aus Schritt 1 ist beendet)
        var fremd = await fremdeInstanz()
        for _ in 0..<20 where fremd != nil {
            try await Task.sleep(for: .milliseconds(250))
            fremd = await fremdeInstanz()
        }
        if let fremd {
            throw NSError(domain: "PfadTests", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Steuerungs-Port \(port) haelt schon eine andere Instanz (\(fremd)); erst beenden, etwa die Mac-App"])
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.startseite", "bibliothek", "-server", adresse, "-server-token", serverToken, "-einrichtung-hinweise", "aus",
                               "-steuerung-port", String(port), "-steuerung-token", token]
        app.launch()
        var bildschirm = ""
        for _ in 0..<240 where bildschirm != "mediathek" {
            bildschirm = (try? await steuerung("GET", "/ansicht", versuche: 1))?["bildschirm"] as? String ?? ""
            if bildschirm != "mediathek" { try await Task.sleep(for: .milliseconds(100)) }
        }
        if bildschirm != "mediathek" {
            let a = try await steuerung("GET", "/ansicht", versuche: 1)
            let d = try await steuerung("GET", "/diagnose", versuche: 1)["steuerung"] as? [String: Any] ?? [:]
            print("PFAD Start auf \(bildschirm): pfad \(a["pfad"] ?? "?") · " + (d["pfad_protokoll"] as? [[String: Any]] ?? []).map {
                "\($0["von"] ?? "") \(($0["alt"] as? [String] ?? []).joined(separator: "/")) -> \(($0["neu"] as? [String] ?? []).joined(separator: "/"))"
            }.joined(separator: " | "))
        }
        XCTAssertEqual(bildschirm, "mediathek")
        return app
    }

    func testDetailseiteBleibtBeimProfilAbgleich() async throws {
        guard let adresse = env["FILMHORT_DEMO"], let serverToken = env["FILMHORT_DEMO_TOKEN"] else {
            throw XCTSkip("FILMHORT_DEMO und FILMHORT_DEMO_TOKEN fehlen (werkzeuge/demo-server.sh)")
        }
        let profile = (try await server(adresse, serverToken, "GET", "/profile")["eintraege"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        guard profile.count > 1 else { throw XCTSkip("Der Server hat keine zwei Profile") }
        let ichVorher = try await server(adresse, serverToken, "GET", "/ich")
        let vorher = try XCTUnwrap(ichVorher["profil_id"] as? String ?? profile.first)
        let anderes = try XCTUnwrap(profile.first { $0 != vorher })

        // 1. Start: die App merkt sich das aktive Profil (nachrangig nach dem Kern)
        var app = try await starte(adresse, serverToken)
        try await Task.sleep(for: .seconds(4))
        app.terminate()

        // 2. Der Server fuehrt fuer dieses Geraet inzwischen ein anderes Profil
        let ich = try await server(adresse, serverToken, "PATCH", "/ich", ["profil_id": anderes])
        XCTAssertEqual(ich["profil_id"] as? String, anderes, "\(ich)")
        // Ein Titel, den auch das andere Profil sieht
        let liste = try await server(adresse, serverToken, "GET", "/titel?limit=5&art=film")
        let titel = try XCTUnwrap((liste["eintraege"] as? [[String: Any]])?.first?["id"] as? String, "\(liste)")

        // 3. Neuer Start, sofort die Detailseite oeffnen: der Abgleich der Profile kommt danach
        app = try await starte(adresse, serverToken)
        let a = try await steuerung("POST", "/ansicht", ["titel_id": titel])
        XCTAssertEqual((a["pfad"] as? [String])?.last, "titel:\(titel)", "\(a.filter { $0.key != "elemente" })")
        var verloren: [String] = []
        for n in 0..<20 {
            try await Task.sleep(for: .milliseconds(300))
            let p = try await steuerung("GET", "/ansicht")["pfad"] as? [String] ?? []
            if p.last != "titel:\(titel)" { verloren.append("nach \(n * 300) ms: \(p)") }
        }
        let d = try await steuerung("GET", "/diagnose")["steuerung"] as? [String: Any] ?? [:]
        let protokoll = d["pfad_protokoll"] as? [[String: Any]] ?? []
        print("PFAD nachgesetzt \(d["pfad_nachgesetzt"] ?? "?") · " + protokoll.map {
            "\($0["von"] ?? "") \(($0["alt"] as? [String] ?? []).joined(separator: "/")) -> \(($0["neu"] as? [String] ?? []).joined(separator: "/"))"
        }.joined(separator: " | "))
        let pr = try await steuerung("GET", "/profil")
        _ = try? await server(adresse, serverToken, "PATCH", "/ich", ["profil_id": vorher])
        XCTAssertEqual(verloren, [], "die Detailseite bleibt im Pfad")
        XCTAssertEqual(d["pfad_nachgesetzt"] as? Int, 0, "nichts nachzusetzen")
        let weg = protokoll.filter { ($0["alt"] as? [String] ?? []).contains("titel:\(titel)") && !($0["neu"] as? [String] ?? []).contains("titel:\(titel)") }
        XCTAssertTrue(weg.isEmpty, "niemand nimmt die Detailseite aus dem Pfad: \(weg)")
        // Die Seite hat ihren Titel (frisch geladen, nicht leer)
        let ansicht = try await steuerung("GET", "/ansicht")
        XCTAssertFalse((ansicht["titel"] as? String ?? "").isEmpty, "\(ansicht.filter { $0.key != "elemente" })")
        let ids = (ansicht["elemente"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        XCTAssertTrue(ids.contains { $0.hasPrefix("abspielen:") || $0.hasPrefix("meta:") }, "Detailseite mit Inhalt: \(ids.prefix(12))")
        // Das Profil der App ist das des Servers
        print("PFAD Profil der App nach dem Abgleich: \(pr["aktiv"] ?? "?") (Server: \(anderes))")
        XCTAssertEqual(pr["aktiv"] as? String, anderes, "\(pr.filter { $0.key != "eintraege" })")
    }
}

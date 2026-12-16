import Foundation

/// Testdaten direkt vom Server lesen (nur GET), damit UI-Tests gegen den Pi und den Demo-Server dieselben Schritte gehen,
/// ohne feste Kennungen wie tit-33: etwa der erste Film mit Status vorschlag. Das Zertifikat des Pi ist selbst
/// signiert; vertraut wird nur dem Rechner aus FILMHORT_SERVER (der Test selbst, nicht die App: die nagelt mit -server-pin).
final class ServerDaten: NSObject, URLSessionDelegate, @unchecked Sendable {
    let server: String
    let token: String
    private lazy var sitzung = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

    init(server: String, token: String) {
        self.server = server
        self.token = token
    }

    /// Aus TEST_RUNNER_FILMHORT_SERVER/_TOKEN, sonst nil
    static var ausUmgebung: ServerDaten? {
        let env = ProcessInfo.processInfo.environment
        guard let s = env["FILMHORT_SERVER"], let t = env["FILMHORT_TOKEN"] else { return nil }
        return ServerDaten(server: s, token: t)
    }

    /// GET /api/v1<pfad>; nil bei Fehler
    func json(_ pfad: String) -> [String: Any]? {
        guard let url = URL(string: server + "/api/v1" + pfad) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let fertig = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ergebnis: [String: Any]?
        sitzung.dataTask(with: r) { d, a, _ in
            if (a as? HTTPURLResponse)?.statusCode == 200, let d {
                ergebnis = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            }
            fertig.signal()
        }.resume()
        _ = fertig.wait(timeout: .now() + 20)
        return ergebnis
    }

    /// Eintraege einer Liste (GET /titel?…)
    func eintraege(_ pfad: String) -> [[String: Any]] {
        json(pfad)?["eintraege"] as? [[String: Any]] ?? []
    }

    /// Erster Film eines Status (Pi: tit-30 bestaetigt, tit-7 vorschlag; Demo-Server: tit-2001, tit-2006)
    func film(status: String) -> (id: String, titel: String)? {
        guard let e = eintraege("/titel?art=film&status=\(status)&limit=1").first, let id = e["id"] as? String,
              let t = e["titel"] as? String else { return nil }
        return (id, t)
    }

    /// Laeuft der Test gegen den Demo-Server (FILMHORT_DEMO gleich FILMHORT_SERVER)? Nur dort duerfen Tests schreiben.
    static var gegenDemo: Bool {
        let env = ProcessInfo.processInfo.environment
        guard let d = env["FILMHORT_DEMO"], let s = env["FILMHORT_SERVER"] else { return false }
        return d == s
    }

    /// Nur gegen den Demo-Server (er haelt alles im Speicher, ein Neustart stellt den Katalog wieder her): einen Titel
    /// als zuletzt gesehen melden (`PUT /fortschritt/{id}` mit `geaendert_am` jetzt), damit er in Weiterschauen vorn
    /// steht, egal was fruehere Tests im selben Lauf gespielt haben. Der Fortschritt ist am Demo-Server nicht je Profil.
    static func demoZuletztGesehen(_ demo: String, token: String, titel: String, position: Double) {
        guard let url = URL(string: demo + "/api/v1/fortschritt/" + titel) else { return }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "PUT"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let jetzt = ISO8601DateFormatter().string(from: Date())
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["position": position, "geaendert_am": jetzt])
        let fertig = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: r) { _, _, _ in fertig.signal() }.resume()
        _ = fertig.wait(timeout: .now() + 20)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           challenge.protectionSpace.host == URL(string: server)?.host, let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}

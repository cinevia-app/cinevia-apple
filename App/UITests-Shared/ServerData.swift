import Foundation

/// Reads test data directly from the server (GET only), so UI tests take the same steps against the Pi and the demo
/// server without fixed ids like tit-33: e.g. the first movie with status vorschlag. The Pi's certificate is self-signed;
/// only the host from CINEVIA_SERVER is trusted (by the test itself, not the app: that one pins with -server-pin).
final class ServerData: NSObject, URLSessionDelegate, @unchecked Sendable {
    let server: String
    let token: String
    private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

    init(server: String, token: String) {
        self.server = server
        self.token = token
    }

    /// From TEST_RUNNER_CINEVIA_SERVER/_TOKEN, otherwise nil
    static var fromEnvironment: ServerData? {
        let env = ProcessInfo.processInfo.environment
        guard let s = env["CINEVIA_SERVER"], let t = env["CINEVIA_TOKEN"] else { return nil }
        return ServerData(server: s, token: t)
    }

    /// GET /api/v2<path>; nil on error
    func json(_ path: String) -> [String: Any]? {
        guard let url = URL(string: server + "/api/v2" + path) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: [String: Any]?
        session.dataTask(with: r) { d, a, _ in
            if (a as? HTTPURLResponse)?.statusCode == 200, let d {
                result = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
            }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 20)
        return result
    }

    /// Entries of a list (GET /titles?…)
    func items(_ path: String) -> [[String: Any]] {
        json(path)?["items"] as? [[String: Any]] ?? []
    }

    /// First movie with a status (Pi: tit-30 confirmed, tit-7 suggestion; demo server: tit-2001, tit-2006)
    func movie(status: String) -> (id: String, title: String)? {
        guard let e = items("/titles?kind=movie&status=\(status)&limit=1").first, let id = e["id"] as? String,
              let t = e["title"] as? String else { return nil }
        return (id, t)
    }

    /// Is the test running against the demo server (CINEVIA_DEMO equals CINEVIA_SERVER)? Only there may tests write.
    static var isAgainstDemo: Bool {
        let env = ProcessInfo.processInfo.environment
        guard let d = env["CINEVIA_DEMO"], let s = env["CINEVIA_SERVER"] else { return false }
        return d == s
    }

    /// Only against the demo server (it keeps everything in memory, a restart restores the catalog): reports a title as
    /// last watched (`PUT /progress/{id}` with `changed_at` now), so it is first in Continue Watching, no matter
    /// what earlier tests in the same run played. Progress on the demo server is not per profile.
    static func demoLastWatched(_ demo: String, token: String, title: String, position: Double) {
        guard let url = URL(string: demo + "/api/v2/progress/" + title) else { return }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "PUT"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let now = ISO8601DateFormatter().string(from: Date())
        // An earlier test may have stored the duration of the short clip: then this position would count as watched to the end
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["position": position, "watched": false, "changed_at": now])
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: r) { _, _, _ in done.signal() }.resume()
        _ = done.wait(timeout: .now() + 20)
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

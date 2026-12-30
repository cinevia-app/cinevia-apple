import XCTest

/// The path stays on a just opened detail page, even if the app notices at launch that the last remembered profile is
/// not the one the server keeps for this device (task Engine 41, item 2; docs/offen.md 1s). Previously the sync
/// (the profile change in the UI, deferred after the start) emptied the lists and reset the path to the library: a
/// detail page that restoration, a link or the control API had opened during this launch was gone again
/// (`navigate title_id` "got lost", 1q (7)).
///
/// Switches the active profile of the demo token and back at the end; only against the demo server.
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_DEMO_TOKEN=demo xcodebuild test … \
///       -only-testing:Cinevia-tvOS-UITests/PfadTests
@MainActor
final class PathTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47898
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: Any]? = nil, attempts: Int = 20) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 60)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var last = ""
        for _ in 0..<attempts {
            do {
                let (d, _) = try await URLSession.shared.data(for: r)
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                last = "\(error)"
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        XCTFail("Control API unreachable: \(last)")
        return [:]
    }

    func server(_ address: String, _ serverToken: String, _ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: address + "/api/v2" + path)!, timeoutInterval: 15)
        r.httpMethod = method
        r.setValue("Bearer \(serverToken)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (d, _) = try await URLSession.shared.data(for: r)
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    /// If another instance already answers on the port, the test talks to it instead of the just launched app: the
    /// simulator shares the Mac's loopback, and a Mac app with the same control port (e.g. from
    /// `scripts/hints-check.py`, on a detail page) reported `title` instead of `library` (docs/offen.md 1w (1)).
    func foreignInstance() async -> String? {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/diagnostics")!, timeoutInterval: 3)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (d, _) = try? await URLSession.shared.data(for: r) else { return nil }
        let j = (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        let device = (j["feedback_attachment"] as? String ?? "").split(separator: "\n").first { $0.hasPrefix("Device:") }
        return device.map(String.init) ?? "unknown"
    }

    func start(_ address: String, _ serverToken: String) async throws -> XCUIApplication {
        // Before the start nobody may answer on the port (the own instance from step 1 has ended)
        var foreign = await foreignInstance()
        for _ in 0..<20 where foreign != nil {
            try await Task.sleep(for: .milliseconds(250))
            foreign = await foreignInstance()
        }
        if let foreign {
            throw NSError(domain: "PfadTests", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Control port \(port) is already held by another instance (\(foreign)); quit it first, e.g. the Mac app"])
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", address, "-server-token", serverToken, "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", token]
        app.launch()
        var display = ""
        for _ in 0..<240 where display != "library" {
            display = (try? await control("GET", "/view", attempts: 1))?["screen"] as? String ?? ""
            if display != "library" { try await Task.sleep(for: .milliseconds(100)) }
        }
        if display != "library" {
            let a = try await control("GET", "/view", attempts: 1)
            let d = try await control("GET", "/diagnostics", attempts: 1)["control"] as? [String: Any] ?? [:]
            print("PATH start on \(display): pfad \(a["path"] ?? "?") · " + (d["path_log"] as? [[String: Any]] ?? []).map {
                "\($0["from"] ?? "") \(($0["alt"] as? [String] ?? []).joined(separator: "/")) -> \(($0["new"] as? [String] ?? []).joined(separator: "/"))"
            }.joined(separator: " | "))
        }
        XCTAssertEqual(display, "library")
        return app
    }

    func testDetailPageStaysDuringProfileSync() async throws {
        guard let address = env["CINEVIA_DEMO"], let serverToken = env["CINEVIA_DEMO_TOKEN"] else {
            throw XCTSkip("CINEVIA_DEMO and CINEVIA_DEMO_TOKEN missing (scripts/demo-server.sh)")
        }
        let profile = (try await server(address, serverToken, "GET", "/profiles")["items"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        guard profile.count > 1 else { throw XCTSkip("The server does not have two profiles") }
        let meBefore = try await server(address, serverToken, "GET", "/me")
        let before = try XCTUnwrap(meBefore["profile_id"] as? String ?? profile.first)
        let other = try XCTUnwrap(profile.first { $0 != before })

        // 1. Launch: the app remembers the active profile (deferred after the core)
        var app = try await start(address, serverToken)
        try await Task.sleep(for: .seconds(4))
        app.terminate()

        // 2. The server meanwhile keeps a different profile for this device
        let me = try await server(address, serverToken, "PATCH", "/me", ["profile_id": other])
        XCTAssertEqual(me["profile_id"] as? String, other, "\(me)")
        // A title that the other profile sees too
        let list = try await server(address, serverToken, "GET", "/titles?limit=5&kind=movie")
        let title = try XCTUnwrap((list["items"] as? [[String: Any]])?.first?["id"] as? String, "\(list)")

        // 3. New launch, open the detail page right away: the profile sync comes afterwards
        app = try await start(address, serverToken)
        let a = try await control("POST", "/view", ["title_id": title])
        XCTAssertEqual((a["path"] as? [String])?.last, "title:\(title)", "\(a.filter { $0.key != "elements" })")
        var lost: [String] = []
        for n in 0..<20 {
            try await Task.sleep(for: .milliseconds(300))
            let p = try await control("GET", "/view")["path"] as? [String] ?? []
            if p.last != "title:\(title)" { lost.append("after \(n * 300) ms: \(p)") }
        }
        let d = try await control("GET", "/diagnostics")["control"] as? [String: Any] ?? [:]
        let proto = d["path_log"] as? [[String: Any]] ?? []
        print("PATH nachgesetzt \(d["path_updated"] ?? "?") · " + proto.map {
            "\($0["from"] ?? "") \(($0["alt"] as? [String] ?? []).joined(separator: "/")) -> \(($0["new"] as? [String] ?? []).joined(separator: "/"))"
        }.joined(separator: " | "))
        let pr = try await control("GET", "/profile")
        _ = try? await server(address, serverToken, "PATCH", "/me", ["profile_id": before])
        XCTAssertEqual(lost, [], "the detail page stays in the path")
        XCTAssertEqual(d["path_updated"] as? Int, 0, "nothing to re-apply")
        let method = proto.filter { ($0["alt"] as? [String] ?? []).contains("title:\(title)") && !($0["new"] as? [String] ?? []).contains("title:\(title)") }
        XCTAssertTrue(method.isEmpty, "nobody removes the detail page from the path: \(method)")
        // The page has its title (freshly loaded, not empty)
        let viewNode = try await control("GET", "/view")
        XCTAssertFalse((viewNode["title"] as? String ?? "").isEmpty, "\(viewNode.filter { $0.key != "elements" })")
        let ids = (viewNode["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        XCTAssertTrue(ids.contains { $0.hasPrefix("play:") || $0.hasPrefix("meta:") }, "Detail page with content: \(ids.prefix(12))")
        // The app's profile is the server's
        print("PATH app profile after the sync: \(pr["active"] ?? "?") (server: \(other))")
        XCTAssertEqual(pr["active"] as? String, other, "\(pr.filter { $0.key != "items" })")
    }
}

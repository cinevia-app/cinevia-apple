import XCTest

/// The server's tolerant search (server session 30) in the library: the server's order, `match_reason` subtly on the
/// tile, the same fields in the control API's `search`, empty result list with a notice, at most one request in flight
/// while typing. Read-only against any server (Pi: read token, no first launch): the search term comes from the catalog
/// itself (a word of an original title that is not in the title), the server names the expected reason.
///
///     TEST_RUNNER_CINEVIA_SERVER=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_TOKEN=demo xcodebuild test … -only-testing:…/SucheTests
@MainActor
final class SearchTests: XCTestCase {
    let port = 47_907
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: String]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 30)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var last = ""
        for _ in 0..<20 {
            do {
                let (d, _) = try await URLSession.shared.data(for: r)
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                last = "\(error)"
                try await Task.sleep(for: .seconds(1))
            }
        }
        XCTFail("Control API unreachable: \(last)")
        return [:]
    }

    /// Tiles according to the control API (`get_view`): on tvOS the grid below Continue Watching and Watchlist is
    /// often off screen, where XCUITest has no tile yet
    func tilesAppear(seconds: Int = 40) async throws -> Bool {
        for _ in 0..<seconds {
            if let a = try? await control("GET", "/view"),
               (a["elements"] as? [[String: Any]] ?? []).contains(where: { e in
                   (e["id"] as? String).map { $0.hasPrefix("title:") || $0.hasPrefix("series:") } ?? false }) { return true }
            try await Task.sleep(for: .seconds(1))
        }
        return false
    }

    func start() async throws -> (XCUIApplication, ServerData) {
        let env = ProcessInfo.processInfo.environment
        guard let data = ServerData.fromEnvironment else { throw XCTSkip("CINEVIA_SERVER and CINEVIA_TOKEN missing (TEST_RUNNER_…)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", data.server, "-server-token", data.token, "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", token]
            + (env["CINEVIA_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        let tiles = try await tilesAppear()
        XCTAssertTrue(tiles, "Library with tiles")
        return (app, data)
    }

    /// Lowercase without accents, words (like the server's normal form, without the article rule)
    static func words(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// A word of an original title that does not occur in the title (at least five letters)
    func searchTerm(_ data: ServerData) -> String? {
        for e in data.items("/titles?kind=movie&limit=500") {
            guard let o = e["original_title"] as? String, let t = e["title"] as? String else { continue }
            let inTitle = Set(Self.words(t))
            // No title word that starts with the word or contains it (otherwise the title itself would match)
            let matches: (String) -> Bool = { w in
                w.count >= 5 && w.allSatisfy(\.isLetter) && !inTitle.contains { $0.contains(w) || w.hasPrefix($0) }
            }
            if let w = Self.words(o).first(where: matches) { return w }
        }
        return nil
    }

    static func encoded(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }

    func testMatchReasonAndEmptyList() async throws {
        let (app, data) = try await start()
        guard let word = searchTerm(data) else { throw XCTSkip("No movie with its own original title in the catalog") }
        let response = data.items("/titles?search=\(Self.encoded(word))&limit=20")
        guard let earliest = response.first, let id = earliest["id"] as? String, let reason = earliest["match_reason"] as? String else {
            throw XCTSkip("Server without match_reason (before server session 30) or no match for \(word)")
        }
        print("SEARCH \(word): \(response.count) matches, first \(id) \(reason)")

        try await control("POST", "/view", ["screen": "library"])
        let a = try await control("POST", "/view", ["search": word])
        let tiles = (a["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            .filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") }
        // The server's order: the best match comes first (movies; episodes are grouped in their series)
        if earliest["series"] == nil || earliest["series"] is NSNull {
            XCTAssertEqual(tiles.first, "title:\(id)", "first tile as on the server: \(tiles)")
        }
        // Reason on the tile (matches in the title itself need no notice)
        if !["title", "title_start", "title_words", "title_partial", "year"].contains(reason), earliest["series"] == nil || earliest["series"] is NSNull {
            XCTAssertTrue(element(app, "match_reason:\(reason):title:\(id)").waitForExistence(timeout: 10),
                          "Notice match_reason:\(reason) on title:\(id)")
        }
        // Control API `search`: the same fields
        let s = try await control("GET", "/search?text=\(Self.encoded(word))&limit=20")
        let t = (s["results"] as? [[String: Any]] ?? []).first { $0["title_id"] as? String == id }
        XCTAssertEqual(t?["match_reason"] as? String, reason, "search returns match_reason: \(String(describing: t))")

        // Empty result list with notice
        try await control("POST", "/view", ["search": "qxzvjw"])
        XCTAssertTrue(element(app, "search_empty").waitForExistence(timeout: 10), "Notice on empty result list")
        let d = try await control("GET", "/diagnostics")
        let z = d["search"] as? [String: Any] ?? [:]
        print("SEARCH numbers: \(z)")
        XCTAssertEqual(z["at_most_in_flight"] as? Int, 1, "at most one search request in flight")
        try await control("POST", "/view", ["search": ""])
    }

    #if os(iOS)
    /// Typing like a person: every key changes the search text; 250 ms delay and cancelling old requests keep the
    /// requests few, never two at once, and the result matches the last text.
    func testTypingOneRequestInFlight() async throws {
        let (app, data) = try await start()
        guard let word = searchTerm(data) else { throw XCTSkip("No movie with its own original title in the catalog") }
        guard let earliest = data.items("/titles?search=\(Self.encoded(word))&limit=5").first, let id = earliest["id"] as? String else {
            throw XCTSkip("no match for \(word)")
        }
        let before = (try await control("GET", "/diagnostics"))["search"] as? [String: Any] ?? [:]
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Search field")
        field.tap()
        for z in word { field.typeText(String(z)) }
        let tile = element(app, "title:\(id)")
        XCTAssertTrue(tile.waitForExistence(timeout: 15), "Match \(id) for \(word)")
        try await Task.sleep(for: .seconds(1))
        let z = (try await control("GET", "/diagnostics"))["search"] as? [String: Any] ?? [:]
        // Further pages (end of the list visible; on the Pi many episodes collapse into a few series tiles) are
        // not a request per key
        let loadedLater = (z["reloaded"] as? Int ?? 0) - (before["reloaded"] as? Int ?? 0)
        let requests = (z["requests"] as? Int ?? 0) - (before["requests"] as? Int ?? 0) - loadedLater
        print("SEARCH typed \(word.count) characters: \(requests) requests, \(z)")
        XCTAssertEqual(z["at_most_in_flight"] as? Int, 1, "never two search requests at once")
        XCTAssertLessThanOrEqual(requests, word.count, "at most one request per key")
        XCTAssertEqual(z["last_text"] as? String, word, "Result belongs to the last text")
    }
    #endif
}

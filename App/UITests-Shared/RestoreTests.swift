import XCTest

/// State restoration, library (task Engine 29, item 3): search, filter, sorting and scroll position survive quitting
/// the app (like tvOS and iOS, which evict it from memory). Against a synthetic catalog (about 1600 titles), so that
/// there is something to scroll:
///
///     DEMO_SYNTHETIC=1600 DEMO_PORT=8781 scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_SYNTHETIC=http://127.0.0.1:8781 xcodebuild test … -only-testing:…/RestoreTests
///
/// First launch with `-restore off` (writes, restores nothing), second with `-restore on`.
/// Scrolling uses the platform's input (swipe or Siri Remote), checked via diagnose
/// (`restoration`) and get_view.
@MainActor
final class RestoreTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_888
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 30)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var last = ""
        for _ in 0..<30 {
            do {
                let (d, a) = try await URLSession.shared.data(for: r)
                let status = (a as? HTTPURLResponse)?.statusCode ?? 0
                XCTAssertEqual(status, 200, "\(method) \(path): \(String(decoding: d, as: UTF8.self).prefix(300))")
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                last = "\(error)"
                try await Task.sleep(for: .seconds(1))  // control API is still starting
            }
        }
        XCTFail("Control API unreachable: \(last)")
        return [:]
    }

    func start(_ server: String, restore: Bool) async throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", "demo", "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", token,
                               "-restore", restore ? "on" : "off"]
        app.launch()
        // Library with tiles. If the launch lands elsewhere (state of an earlier test, selection), go to the library via
        // the control API only after 5 s: when restoring, the remembered path should take effect first.
        var last = ""
        for n in 0..<60 {
            let a = try await control("GET", "/view")
            let ids = ((a["elements"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
            let display = a["screen"] as? String ?? "-"
            if display == "library", ids.contains(where: { $0.hasPrefix("title:") || $0.hasPrefix("series:") }) { return app }
            // Playback of an earlier test in the state: the "Resume at …?" card asks; here the library
            if ids.contains("restore_library") {
                try await control("POST", "/view", ["activate": "restore_library"])
                continue
            }
            last = "\(display), \(ids.prefix(8))"
            if n == 10, display != "library" { try await control("POST", "/view", ["screen": "library"]) }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("Library without tiles: \(last)")
        return app
    }

    func restoration() async throws -> [String: Any] {
        (try await control("GET", "/diagnostics")["restore"] as? [String: Any]) ?? [:]
    }

    func elements() async throws -> [String: [String: Any]] {
        let a = try await control("GET", "/view")
        var r: [String: [String: Any]] = [:]
        for e in (a["elements"] as? [[String: Any]]) ?? [] { if let id = e["id"] as? String { r[id] = e } }
        return r
    }

    /// Scroll down with the platform's input
    func scrollDown(_ app: XCUIApplication, _ n: Int) async throws {
        #if os(tvOS)
        for _ in 0..<n {
            XCUIRemote.shared.press(.down)
            try await Task.sleep(for: .milliseconds(350))
        }
        #else
        for _ in 0..<n { app.swipeUp() }
        #endif
        try await Task.sleep(for: .seconds(2))  // scrolling ended: the grid remembers the tile
    }

    /// Movies filter, sorting by year, scrolled; after the restart the same list at the same position
    func testFilterSortingAndScrollPosition() async throws {
        guard let server = env["CINEVIA_SYNTHETIC"] else { throw XCTSkip("CINEVIA_SYNTHETIC missing (DEMO_SYNTHETIC=1600 scripts/demo-server.sh)") }
        var app = try await start(server, restore: false)
        try await control("POST", "/view", ["activate": "filter"])  // all -> movies
        let hasSorting = try await elements()["sort"] != nil
        if hasSorting { try await control("POST", "/view", ["activate": "sort"]) }  // catalog -> jahr
        try await Task.sleep(for: .seconds(2))
        try await scrollDown(app, 6)
        var w = try await restoration()
        let saved = try XCTUnwrap(w["saved_library"] as? [String: Any], "\(w)")
        let up = try XCTUnwrap(saved["top"] as? String, "Scroll position remembered: \(w)")
        XCTAssertEqual(saved["filter"] as? String, "movies")
        let sort = saved["sort"] as? String
        if hasSorting { XCTAssertEqual(sort, "year") }
        XCTAssertEqual(w["visible_top"] as? String, up)
        // Wait briefly (writing in the background), then quit like the system
        try await Task.sleep(for: .seconds(1))
        app.terminate()

        app = try await start(server, restore: true)
        for _ in 0..<40 {
            w = try await restoration()
            if w["roll_result"] as? String != nil { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let restored = try XCTUnwrap(w["library_restored"] as? [String: Any], "\(w)")
        XCTAssertEqual(restored["filter"] as? String, "movies")
        XCTAssertEqual(restored["top"] as? String, up)
        if hasSorting { XCTAssertEqual(restored["sort"] as? String, sort) }
        let result = w["roll_result"] as? String ?? ""
        #if os(tvOS)
        XCTAssertTrue(result.hasPrefix("fokus \(up)"), result)
        var focus: String?
        for _ in 0..<20 {
            focus = try await control("GET", "/view")["focus"] as? String
            if focus == up { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(focus, up, "Focus on the remembered tile")
        #else
        XCTAssertTrue(result.hasPrefix("gerollt \(up)"), result)
        #endif
        let e = try await elements()
        XCTAssertEqual(e["filter"]?["text"] as? String, "movies")
        if hasSorting { XCTAssertEqual(e["sort"]?["text"] as? String, sort) }
        // The tile is on screen (not only in the list)
        let k = element(app, up)
        XCTAssertTrue(k.waitForExistence(timeout: 10), up)
        XCTAssertTrue(app.frame.intersects(k.frame), "Tile \(up) on screen: \(k.frame) in \(app.frame)")
        // Scrolling remembers the new position again (after restoring)
        try await scrollDown(app, 3)
        w = try await restoration()
        XCTAssertNotNil((w["saved_library"] as? [String: Any])?["top"] as? String)
        app.terminate()
    }

    /// Search and filter; the scroll position of the previous list no longer applies afterwards (list starts at the top)
    func testSearchAndFilter() async throws {
        guard let server = env["CINEVIA_SYNTHETIC"] else { throw XCTSkip("CINEVIA_SYNTHETIC missing (DEMO_SYNTHETIC=1600 scripts/demo-server.sh)") }
        var app = try await start(server, restore: false)
        try await scrollDown(app, 4)
        try await control("POST", "/view", ["activate": "filter"])  // all -> movies
        try await control("POST", "/view", ["search": "Winter"])
        // Search is remembered after 1 s of quiet
        var w: [String: Any] = [:]
        for _ in 0..<20 {
            w = try await restoration()
            if (w["saved_library"] as? [String: Any])?["search"] as? String == "Winter" { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let g = try XCTUnwrap(w["saved_library"] as? [String: Any], "\(w)")
        XCTAssertEqual(g["search"] as? String, "Winter")
        XCTAssertEqual(g["filter"] as? String, "movies")
        let before = try await elements().keys.filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") }.sorted()
        XCTAssertFalse(before.isEmpty, "Search Winter with filter filme has matches")
        #if os(tvOS)
        // tvOS keeps the focus on a tile that is also in the new list; if the grid then scrolls to it, it is the
        // remembered position (the grid discards scroll ends from before the switch). Never a tile that does not
        // exist in the new list (docs/offen.md 1p).
        if let up = g["top"] as? String {
            XCTAssertTrue(before.contains(up), "remembered tile is in the new list: \(up), list \(before.prefix(12))")
        }
        #else
        XCTAssertNil(g["top"] as? String, "new list starts at the top: \(g)")
        #endif
        app.terminate()

        app = try await start(server, restore: true)
        var e: [String: [String: Any]] = [:]
        for _ in 0..<30 {
            e = try await elements()
            if e["search"]?["text"] as? String == "Winter" { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(e["search"]?["text"] as? String, "Winter", "Search is back")
        XCTAssertEqual(e["filter"]?["text"] as? String, "movies")
        for _ in 0..<20 {
            let after = try await elements().keys.filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") }.sorted()
            if after == before { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let after = try await elements().keys.filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") }.sorted()
        XCTAssertEqual(after, before, "the same matches")
        w = try await restoration()
        if let up = g["top"] as? String {
            // tvOS with a remembered tile of the new list: restoration scrolls there and sets the focus
            for _ in 0..<30 where w["roll_target"] as? String != nil {
                try await Task.sleep(for: .milliseconds(500))
                w = try await restoration()
            }
            XCTAssertNil(w["roll_target"] as? String, "Scroll target done: \(w)")
            XCTAssertTrue((w["roll_result"] as? String)?.hasPrefix("fokus \(up)") == true, "Focus back on \(up): \(w)")
        } else {
            XCTAssertNil(w["roll_target"] as? String, "no scroll target")
        }
        app.terminate()
    }
}

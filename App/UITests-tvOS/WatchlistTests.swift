import XCTest

/// Watchlist with the Siri Remote: heart on the detail page (between header and versions), "Watchlist" row in the library;
/// against a server without watchlist no heart and no row. The demo server supports the watchlist since c6e8e76; the mock
/// simulates a server without it (404 "Unknown path" on /lists).
///
///     scripts/demo-server.sh --background
///     scripts/watchlist-mock.py --port 8796 --without-watchlist &
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_WITHOUT_WATCHLIST=http://127.0.0.1:8796 \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/WatchlistTests
@MainActor
final class WatchlistTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func start(_ server: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "start", "-server", server, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-setup-hints", "off"]
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    @discardableResult
    func pressButton(_ app: XCUIApplication, _ key: XCUIRemote.Button, _ n: Int = 1) -> String {
        for _ in 0..<n {
            remote.press(key)
            Thread.sleep(forTimeInterval: 0.6)
        }
        let f = focus(app)
        print("FOCUS after \(key.rawValue): \(f)")
        return f
    }

    /// From the first tile (Continue Watching: Nordlicht) to the detail page
    func openNordlicht(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "continue_watching:tit-2002").waitForExistence(timeout: 30), "Continue Watching with Nordlicht")
        Thread.sleep(forTimeInterval: 2)
        var f = focus(app)
        for _ in 0..<6 where f != "continue_watching:tit-2002" { f = pressButton(app, f.hasPrefix("continue_watching:") ? .left : .down) }
        XCTAssertEqual(f, "continue_watching:tit-2002")
        pressButton(app, .select)
        let buttonNode = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'continue:' OR identifier BEGINSWITH 'play:'")).firstMatch
        XCTAssertTrue(buttonNode.waitForExistence(timeout: 15), "Detail page")
        Thread.sleep(forTimeInterval: 1)
    }

    /// Prepare the watchlist on the server: PUT or DELETE /lists/watchlist/{id}
    func remember(_ server: String, _ id: String, _ on: Bool) {
        var r = URLRequest(url: URL(string: "\(server)/api/v2/lists/watchlist/\(id)")!, timeoutInterval: 10)
        r.httpMethod = on ? "PUT" : "DELETE"
        r.setValue("Bearer \(env["CINEVIA_DEMO_TOKEN"] ?? "demo")", forHTTPHeaderField: "Authorization")
        if on { r.httpBody = Data("{}".utf8); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let done = expectation(description: "merke \(id)")
        URLSession.shared.dataTask(with: r) { _, _, _ in done.fulfill() }.resume()
        wait(for: [done], timeout: 15)
    }

    func testHeartAndRow() throws {
        guard let server = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        remember(server, "tit-2002", false)
        remember(server, "tit-2003", true)
        // Own initial state: Nordlicht first in Continue Watching, even if an earlier test played tit-2001
        ServerData.demoLastWatched(server, token: env["CINEVIA_DEMO_TOKEN"] ?? "demo", title: "tit-2002", position: 2310)
        let app = start(server)
        XCTAssertTrue(element(app, "watchlist:tit-2003").waitForExistence(timeout: 30), "Watchlist row with the Kartograf")
        openNordlicht(app)
        let heart = element(app, "remember")
        XCTAssertTrue(heart.waitForExistence(timeout: 10), "Heart on the detail page")
        let before = heart.value as? String ?? ""
        print("WATCHLIST before: \(before) / \(heart.label)")
        let start = focus(app)
        XCTAssertTrue(start.hasPrefix("continue:") || start.hasPrefix("play:"), "first focus on Continue Watching, not on the heart: \(start)")
        // New detail page (Engine 51): the heart is on the right in the row of buttons
        var h = start
        for _ in 0..<4 where h != "remember" { h = pressButton(app, .right) }
        XCTAssertEqual(h, "remember", "to the right: the heart")
        pressButton(app, .select)
        let after = before == "on watchlist" ? "not on watchlist" : "on watchlist"
        for _ in 0..<20 where (heart.value as? String) != after { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertEqual(heart.value as? String, after, "Heart toggled")
        XCTAssertEqual(focus(app), "remember", "Focus stays on the heart")
        pressButton(app, .menu)
        let tile = element(app, "watchlist:tit-2002")
        if after == "on watchlist" {
            XCTAssertTrue(tile.waitForExistence(timeout: 10), "Nordlicht in the Watchlist row")
        } else {
            XCTAssertTrue(tile.waitForNonExistence(timeout: 10), "Nordlicht no longer in the row")
        }
        print("WATCHLIST row: " + app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'watchlist:'"))
            .allElementsBoundByIndex.map(\.identifier).joined(separator: " "))
        // From the row: open Kartograf (never started); the first focus is on Play, not on the heart above
        var f = focus(app)
        for _ in 0..<4 where !f.hasPrefix("watchlist:") { f = pressButton(app, .down) }
        for _ in 0..<4 where f != "watchlist:tit-2003" { f = pressButton(app, .right) }
        XCTAssertEqual(f, "watchlist:tit-2003", "Tile in the Watchlist row")
        pressButton(app, .select)
        XCTAssertTrue(element(app, "remember").waitForExistence(timeout: 15), "Detail page of the Kartograf")
        Thread.sleep(forTimeInterval: 1)
        let earliest = focus(app)
        XCTAssertTrue(earliest.hasPrefix("play:"), "first focus on Play: \(earliest)")
        XCTAssertEqual(element(app, "remember").value as? String, "on watchlist")
    }

    func testWithoutWatchlist() throws {
        guard let demo = env["CINEVIA_WITHOUT_WATCHLIST"] else { throw XCTSkip("CINEVIA_WITHOUT_WATCHLIST missing (watchlist-mock.py --without-watchlist)") }
        let app = start(demo)
        openNordlicht(app)
        XCTAssertFalse(element(app, "remember").exists, "Server without watchlist: no heart")
        pressButton(app, .menu)
        XCTAssertTrue(element(app, "continue_watching:tit-2002").waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'watchlist:'")).firstMatch.exists,
                       "Server without watchlist: no row")
    }
}

import XCTest

/// Ways through the app with the Siri Remote that were dead ends in builds 18 and 19 (test on an Apple TV, 2026-12-23).
/// Needs the demo server (`scripts/demo-server.sh`), address in CINEVIA_DEMO:
///
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8820 xcodebuild test … -only-testing:Cinevia-tvOS-UITests/NavigationTests
@MainActor
final class NavigationTests: XCTestCase {
    private var remote: XCUIRemote { XCUIRemote.shared }

    override func setUp() async throws { continueAfterFailure = false }

    private func start(_ startPage: String, server: String = "CINEVIA_DEMO") throws -> XCUIApplication {
        guard let demo = ProcessInfo.processInfo.environment[server] else { throw XCTSkip("\(server) missing (scripts/ui-environment.sh)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", startPage, "-server", demo, "-server-token", "demo", "-setup-hints", "off", "-restore", "off",
                               "-profile-picker", "off", "-AppleLanguages", "(en)"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'new:'"))
            .firstMatch.waitForExistence(timeout: 30), "Library")
        return app
    }

    private func press(_ key: XCUIRemote.Button) {
        remote.press(key)
        Thread.sleep(forTimeInterval: 0.7)
    }

    /// Identifier of the focused element, for tabs and system buttons its label
    private func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let inner = e.descendants(matching: .any).matching(NSPredicate(format: "identifier CONTAINS ':' OR identifier CONTAINS '_'")).firstMatch
        return inner.exists ? inner.identifier : e.label
    }

    private func go(_ app: XCUIApplication, _ key: XCUIRemote.Button, to target: String, most: Int = 10) {
        for _ in 0..<most where focus(app) != target { press(key) }
        XCTAssertEqual(focus(app), target)
    }

    private func tab(_ app: XCUIApplication, _ name: String) {
        for _ in 0..<8 where !["Start", "Movies", "Series", "Library", "Search", "Settings"].contains(focus(app)) { press(.up) }
        go(app, .right, to: name)
    }

    /// The Settings tab opens nothing by itself, and the settings can be left with Menu and with Done.
    func testSettingsCanBeLeft() throws {
        let app = try start("start")
        tab(app, "Settings")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(app.buttons["Done"].exists, "Moving over the tab opens nothing")
        go(app, .down, to: "settings_open")
        press(.select)
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10), "Settings open")
        press(.menu)
        XCTAssertTrue(app.buttons["Done"].waitForNonExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(app.buttons["Done"].exists, "They stay closed after Menu")
        go(app, .up, to: "settings_open")
        press(.select)
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 10))
        for _ in 0..<4 where !app.buttons["Done"].hasFocus { press(.up) }
        press(.select)
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(app.buttons["Done"].exists, "They stay closed after Done")
        go(app, .up, to: "Settings")
        go(app, .left, to: "Start")
    }

    /// VoiceOver reads what the two menus are for and what is set, not only the value.
    func testMenusHaveLabels() throws {
        let app = try start("library")
        for (id, label) in [("sort", "Sort Order"), ("years", "Years")] {
            let e = app.buttons.matching(identifier: id).firstMatch
            XCTAssertTrue(e.waitForExistence(timeout: 15), id)
            XCTAssertEqual(e.label, label)
            XCTAssertFalse((e.value as? String ?? "").isEmpty, "\(id): value")
        }
    }

    /// Down from the Search tab leads into the search field, not past it.
    func testDownReachesSearchField() throws {
        let app = try start("library")
        tab(app, "Search")
        press(.down)
        XCTAssertEqual(focus(app), "search")
    }

    /// A genre chosen in Movies does not filter Search, and is still there on the way back.
    func testGenreStaysInItsSection() throws {
        let app = try start("movies")
        tab(app, "Movies")
        for _ in 0..<3 where !focus(app).hasPrefix("genre:") { press(.down) }
        let all = app.buttons["genre:all"]
        for _ in 0..<4 where focus(app) == "genre:all" { press(.right) }
        let genre = focus(app)
        XCTAssertTrue(genre.hasPrefix("genre:") && genre != "genre:all", genre)
        press(.select)
        XCTAssertFalse(all.isSelected)
        tab(app, "Search")
        XCTAssertTrue(all.waitForExistence(timeout: 5) && all.isSelected, "Search starts without a genre")
        for _ in 0..<4 where focus(app) != "Movies" { press(.left) }
        XCTAssertTrue(app.buttons[genre].waitForExistence(timeout: 5) && app.buttons[genre].isSelected, "Movies kept its genre")
    }

    /// A genre with more titles than one page (100) loads the rest while going down: more rows than one page fills.
    func testGenreLoadsAllPages() throws {
        let app = try start("library", server: "CINEVIA_SYNTHETIC")
        tab(app, "Library")
        for _ in 0..<3 where !focus(app).hasPrefix("genre:") { press(.down) }
        for _ in 0..<4 where focus(app) == "genre:all" { press(.right) }
        XCTAssertTrue(focus(app).hasPrefix("genre:"), focus(app))
        press(.select)
        Thread.sleep(forTimeInterval: 2)
        var rows = Set<String>()
        for _ in 0..<22 {
            press(.down)
            let f = focus(app)
            if f.hasPrefix("title:") || f.hasPrefix("series:") { rows.insert(f) }
        }
        XCTAssertGreaterThan(rows.count, 16, "100 titles fill 12 to 16 rows")
    }

    /// Menu on the tab bar leaves the app instead of showing the selection screen.
    func testMenuOnTabsLeavesApp() throws {
        let app = try start("library")
        tab(app, "Library")
        press(.menu)
        // `app.state` alone keeps its old value; a query updates it
        let end = Date().addingTimeInterval(10)
        while !focus(app).isEmpty || app.state == .runningForeground, Date() < end { Thread.sleep(forTimeInterval: 0.3) }
        XCTAssertNotEqual(app.state, .runningForeground)
    }
}

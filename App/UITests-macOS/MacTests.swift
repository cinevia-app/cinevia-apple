import XCTest

/// Mac with keyboard and mouse against a real server: first launch, sidebar, arrows/Return/Esc in the library.
/// Address and token from the test run's environment (`TEST_RUNNER_<NAME>`):
///
///     TEST_RUNNER_CINEVIA_SERVER=https://pi:48443 TEST_RUNNER_CINEVIA_PIN=<spki> TEST_RUNNER_CINEVIA_TOKEN=<lesen> \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-macOS -destination 'platform=macOS'
///
/// The keyboard selection shows the tile as `isSelected` (trait of the tile). The first launch sends a pairing
/// request to the server (expires there after 5 minutes), no pairing is done.
@MainActor
final class MacTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
    }

    func start() throws -> XCUIApplication {
        guard let server = env["CINEVIA_SERVER"], let token = env["CINEVIA_TOKEN"] else {
            throw XCTSkip("CINEVIA_SERVER and CINEVIA_TOKEN missing (TEST_RUNNER_…)")
        }
        let app = XCUIApplication()
        // -control-port/-token: control API only in memory, otherwise the keychain asks again after a rebuild
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", token, "-control-port", "47871", "-control-token", "uitest"]
            + (env["CINEVIA_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        app.activate()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Identifier of the selected tile ("" if none)
    func selection(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any)
            .matching(NSPredicate(format: "isSelected == true AND (identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:' OR identifier BEGINSWITH 'continue_watching:')"))
            .firstMatch
        return e.exists ? e.identifier : ""
    }

    @discardableResult
    func key(_ app: XCUIApplication, _ k: XCUIKeyboardKey, _ name: String) -> String {
        app.typeKey(k, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.4)
        let a = selection(app)
        print("KEY \(name): \(a)")
        return a
    }

    /// Library: the first arrow key selects the first tile, right, down into the grid, Return opens, Esc goes back,
    /// Esc in the library clears the selection.
    func testKeyboardInLibrary() throws {
        let app = try start()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'series:'")).firstMatch
            .waitForExistence(timeout: 40), "Library with series")
        Thread.sleep(forTimeInterval: 2)
        // Keyboard focus into the library: click once on an empty spot of the heading
        // The library's scroll view is the one containing the first tile (the very first one is the sidebar,
        // finding 10.11.: sidebar x 45 to 255, library 255 to 1325; genre bar and Continue Watching scroll horizontally)
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'series:' OR identifier BEGINSWITH 'title:'")).firstMatch
        let middle = CGPoint(x: tile.frame.midX, y: tile.frame.midY)
        let raster = try XCTUnwrap(app.scrollViews.allElementsBoundByIndex.filter { $0.frame.contains(middle) }
            .max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }, "Library scroll view")
        print("KEY grid \(raster.frame), first tile \(tile.identifier) \(tile.frame)")
        raster.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.02)).click()
        let first = key(app, .rightArrow, "right")
        XCTAssertFalse(first.isEmpty, "first arrow key selects a tile")
        let second = key(app, .rightArrow, "right")
        XCTAssertNotEqual(second, first, "right selects the next one")
        XCTAssertEqual(key(app, .leftArrow, "left"), first, "left goes back")
        let down = key(app, .downArrow, "down")
        XCTAssertNotEqual(down, first, "down selects another tile")
        XCTAssertEqual(key(app, .upArrow, "up"), first, "up back to the same column")
        key(app, .downArrow, "down")
        // Return opens
        app.typeKey(.return, modifierFlags: [])
        let detail = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'play:' OR identifier BEGINSWITH 'episode:' OR identifier BEGINSWITH 'next:'")).firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 15), "Return opens \(down)")
        print("RETURN opens \(down): \(detail.identifier)")
        // Esc back
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element(app, down).waitForExistence(timeout: 5), "Esc back to the library")
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(detail.exists, "Detail page closed")
        XCTAssertEqual(selection(app), down, "Selection stays after going back")
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(selection(app), "", "Esc in the library clears the selection")
    }

    /// Sidebar: Series shows only series, Movies none, "Address & Files" the address field, All everything again.
    func testSidebar() throws {
        let app = try start()
        // First series of the library, whichever server it is (Pi: Akte X, demo server: Die Sternwarte von Oedmark)
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 40))
        let series = first.identifier
        let bar = app.outlines.firstMatch
        XCTAssertTrue(bar.exists, "Sidebar")
        item(bar, "bar:series").click()
        XCTAssertTrue(element(app, series).waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        let movies = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:'")).count
        print("SIDEBAR series: \(movies) single titles")
        XCTAssertEqual(movies, 0, "Series without movies")
        item(bar, "bar:movies").click()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(element(app, series).exists, "Movies without series")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:'")).firstMatch.exists)
        item(bar, "bar:selection").click()
        XCTAssertTrue(element(app, "address").waitForExistence(timeout: 5), "Address field")
        item(bar, "bar:all").click()
        XCTAssertTrue(element(app, series).waitForExistence(timeout: 5), "everything again")
    }

    /// Sidebar entry by its identifier (not by its text: that depends on the language)
    private func item(_ bar: XCUIElement, _ id: String) -> XCUIElement {
        bar.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// First launch without pairing: find server, address via keyboard, Return connects, code field with remaining time.
    func testFirstLaunchWithoutPairing() throws {
        guard let server = env["CINEVIA_SERVER"] else { throw XCTSkip("CINEVIA_SERVER missing") }
        let app = XCUIApplication()
        app.launchArguments = ["-without-server", "-control-port", "47872", "-control-token", "uitest"]
        app.launch()
        app.activate()
        let address = app.textFields["server_address"]
        XCTAssertTrue(address.waitForExistence(timeout: 15), "First launch shows find server")
        XCTAssertTrue(item(app.outlines.firstMatch, "bar:selection").exists, "Sidebar")
        address.click()
        address.typeText(server + "\r")
        let code = app.textFields["code"]
        XCTAssertTrue(code.waitForExistence(timeout: 20), "Code field after connecting")
        let rest = app.staticTexts["code_rest"]
        XCTAssertTrue(rest.waitForExistence(timeout: 3), "Remaining time")
        print("FIRSTLAUNCH Mac: code field, \(rest.label.isEmpty ? (rest.value as? String ?? "") : rest.label)")
    }
}

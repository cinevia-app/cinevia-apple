import XCTest

/// iPhone and iPad with touch against a real server: first launch, series view, confirm matching.
/// Address and tokens from the test run's environment (`TEST_RUNNER_<NAME>`):
///
///     TEST_RUNNER_CINEVIA_SERVER=https://pi:48443 TEST_RUNNER_CINEVIA_PIN=<spki> \
///     TEST_RUNNER_CINEVIA_TOKEN=<lesen> TEST_RUNNER_CINEVIA_MAINTENANCE_TOKEN=<pflegen> \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=…'
///
/// At most one title is confirmed and only against the demo server (`CINEVIA_DEMO` equals `CINEVIA_SERVER`) or
/// explicitly with `CINEVIA_CONFIRM=<title>`; otherwise only look.
@MainActor
final class MediaLibraryTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func start(token: String?, permissions: String? = nil) throws -> XCUIApplication {
        guard let server = env["CINEVIA_SERVER"], let token else { throw XCTSkip("CINEVIA_SERVER or token missing") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", token] + (env["CINEVIA_PIN"].map { ["-server-pin", $0] } ?? [])
            + (permissions.map { ["-server-rights", $0] } ?? [])
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Scroll until the element is visible (lists and grids create rows only while scrolling)
    func scrollTo(_ app: XCUIApplication, _ id: String, max: Int = 25) -> XCUIElement {
        let e = element(app, id)
        var n = 0
        while !(e.exists && e.isHittable), n < max {
            app.swipeUp(velocity: .slow)
            n += 1
        }
        return e
    }

    /// The search field is there in every section: in Movies a show used to be "Nothing found". Emptying the field leads back.
    func testSearchInMoviesFindsShow() throws {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo-server.sh)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "movies", "-server", demo, "-server-token", "demo", "-setup-hints", "off", "-restore", "off"]
        app.launch()
        // A movie of the first row: the grid builds only what is visible
        let show = element(app, "series:ser-n-hafenamt-lindholm"), movie = element(app, "title:tit-2003")
        XCTAssertTrue(movie.waitForExistence(timeout: 30), "Movies")
        XCTAssertFalse(show.exists, "no shows in Movies")
        let field = app.searchFields.firstMatch
        for _ in 0..<3 where !field.isHittable { app.swipeDown() }
        field.tap()
        field.typeText("Hafenamt")
        XCTAssertTrue(show.waitForExistence(timeout: 15), "Show found from Movies")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 8))
        XCTAssertTrue(show.waitForNonExistence(timeout: 15), "without shows as before")
        XCTAssertTrue(movie.waitForExistence(timeout: 15), "Movies again, search field: \(field.exists ? String(describing: field.value) : "gone")")
    }

    var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    func testFirstLaunchWithoutPairing() throws {
        guard let server = env["CINEVIA_SERVER"] else { throw XCTSkip("CINEVIA_SERVER missing") }
        let app = XCUIApplication()
        // Without restoration: an interrupted playback of an earlier test (state.json) put the card "Resume at
        // 0:05?" over the code field after connecting (Engine 45, docs/offen.md 1w (5))
        app.launchArguments = ["-without-server", "-restore", "off"]
        app.launch()
        let address = app.textFields["server_address"]
        XCTAssertTrue(address.waitForExistence(timeout: 15), "First launch shows find server")
        if isIPad { XCTAssertTrue(element(app, "bar:selection").exists, "Sidebar on the iPad") }
        address.tap()
        address.typeText(server + "\n")
        let code = app.textFields["code"]
        XCTAssertTrue(code.waitForExistence(timeout: 20), "Code field after connecting")
        XCTAssertTrue(app.staticTexts["code_rest"].waitForExistence(timeout: 3), "Remaining time")
        // In the full suite there are more rows above the form (known servers), the field is then below the
        // keyboard: the tap hit nothing (hit point -1,-1) and the digits did not arrive
        for _ in 0..<5 where !code.isHittable { app.swipeUp() }
        XCTAssertTrue(code.isHittable, "Code field reachable")
        code.tap()
        code.typeText("12")
        // The boxes follow the field a moment later (once still "empty" in the full suite)
        let pin = element(app, "pin")
        for _ in 0..<15 where pin.value as? String != "1 2" { Thread.sleep(forTimeInterval: 0.2) }
        XCTAssertEqual(pin.value as? String, "1 2", "Boxes show the digits")
        print("FIRSTLAUNCH code field and remaining time present (\(isIPad ? "iPad" : "iPhone"))")
    }

    /// Bring the element fully into the window: half below the edge it counts as hittable, but a tap on its center hits
    /// nothing (finding 10.11.: the genre bar pushes the first tile row to y 655 to 915, window 874 high)
    func fullyVisible(_ app: XCUIApplication, _ e: XCUIElement) {
        let window = app.windows.firstMatch.frame
        for _ in 0..<5 where e.exists && e.frame.maxY > window.maxY - 40 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// Open the first series of the library (Pi: Akte X, demo server: Die Sternwarte von Oedmark): episodes by season,
    /// no episode of the series on its own in the library, tapping the first episode opens its detail page.
    func testSeriesView() throws {
        let app = try start(token: env["CINEVIA_TOKEN"])
        let series = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(series.waitForExistence(timeout: 30), "Series as one entry")
        let seriesID = series.identifier
        if isIPad {
            element(app, "bar:series").tap()
            XCTAssertTrue(element(app, seriesID).waitForExistence(timeout: 5), "Series filter")
            XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:'")).firstMatch.exists,
                           "Series filter without movies")
        }
        let single = Set(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:'"))
            .allElementsBoundByIndex.map(\.identifier))
        let tile = element(app, seriesID)
        fullyVisible(app, tile)
        print("SERIES \(seriesID) frame \(tile.frame), window \(app.windows.firstMatch.frame)")
        tile.tap()
        // The series view loads episodes only after opening (GET /series/{id}/episodes; on the Pi 200 episodes of Akte X)
        let first = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'episode:'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 30), "Episodes in the series view")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'season:'")).firstMatch.exists,
                      "Season as section")
        let episode = String(first.identifier.dropFirst("episode:".count))
        XCTAssertFalse(single.contains("title:\(episode)"), "Episode \(episode) not on its own in the library")
        let episodes = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'episode:'")).count
        print("SERIES \(seriesID): \(episodes) episodes visible, first \(episode)")
        fullyVisible(app, first)
        first.tap()
        // Detail page: versions to play or (DVD without MPEG-2, on the Pi Akte X) the "Convert" card;
        // the card stays untouched (do not create a job against the Pi)
        let page = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'play:' OR identifier == 'convert'"))
            .firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 15), "Episode detail page")
        XCTAssertTrue(element(app, "meta:episode").exists, "Episode in the detail page header")
        print("SERIES detail page \(episode): \(page.identifier)")
    }

    /// Home page setting (app.startseite, here as a UserDefaults launch argument): the library starts with series.
    func testHomePageSeries() throws {
        guard let server = env["CINEVIA_SERVER"], let token = env["CINEVIA_TOKEN"] else { throw XCTSkip("CINEVIA_SERVER or token missing") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", token, "-app.home", "series"]
            + (env["CINEVIA_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'series:'")).firstMatch
            .waitForExistence(timeout: 30), "Series")
        Thread.sleep(forTimeInterval: 1)
        let movies = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:'")).count
        print("HOMEPAGE serien: \(movies) single titles")
        XCTAssertEqual(movies, 0, "Series home page shows no movies")
    }

    /// Matching on the detail page: first movie with status vorschlag from the server (`ServerData`, Pi: tit-7, demo server:
    /// tit-2006), search, look at status and candidate. Confirmation only against the demo server (CINEVIA_DEMO equals
    /// CINEVIA_SERVER) or the title from CINEVIA_CONFIRM; against the Pi read only.
    func testConfirmMatching() throws {
        guard let d = ServerData.fromEnvironment else { throw XCTSkip("CINEVIA_SERVER or token missing") }
        let demo = ServerData.isAgainstDemo
        let maintenance = env["CINEVIA_MAINTENANCE_TOKEN"] ?? (demo ? env["CINEVIA_TOKEN"] : nil)
        let movie: (id: String, title: String)
        if let b = env["CINEVIA_CONFIRM"], let t = d.json("/titles/\(b)")?["identity"] as? [String: Any], let n = t["title"] as? String {
            movie = (b, n)
        } else if let f = d.movie(status: "suggestion") {
            movie = f
        } else {
            throw XCTSkip("Server without a movie with status vorschlag")
        }
        let id = movie.id
        let app = try start(token: maintenance, permissions: "lesen,play,control,pflegen")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'series:' OR identifier BEGINSWITH 'title:'"))
            .firstMatch.waitForExistence(timeout: 30), "Library")
        let search = app.searchFields.firstMatch
        if !search.exists { app.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5), "Search field")
        search.tap()
        search.typeText(movie.title)
        let tile = element(app, "title:\(id)")
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "Match \(id) (\(movie.title))")
        tile.tap()
        let status = scrollTo(app, "matching_confirm")
        // Identifier "matching_status:<server status>", the text depends on the language
        let text = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'matching_status:'")).firstMatch
        if !status.exists {
            // already confirmed (earlier run): then only check the display
            XCTAssertTrue(text.exists && text.identifier == "matching_status:confirmed", "Status: \(text.exists ? text.identifier : "-")")
            print("MATCHING \(id) was already confirmed: \(text.label)")
            return
        }
        XCTAssertTrue(element(app, "candidate:0").exists, "Candidate from /review")
        print("MATCHING before: \(text.exists ? text.label : "-")")
        guard demo || env["CINEVIA_CONFIRM"] == id else {
            print("MATCHING not confirmed (not the demo server, CINEVIA_CONFIRM not set)")
            return
        }
        status.tap()
        let new = app.staticTexts["matching_status:confirmed"]
        XCTAssertTrue(new.waitForExistence(timeout: 15), "Status after confirming: \(text.label)")
        XCTAssertFalse(element(app, "matching_confirm").exists, "Button gone")
        print("MATCHING after: \(new.label)")
    }
}

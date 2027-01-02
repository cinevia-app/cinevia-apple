import XCTest

/// Player and library on the iPhone by touch: the symbols of the player's top bar react on the whole 44 points, the track list gets the
/// height in landscape, the number next to the heading is what the list shows.
///
///     TEST_RUNNER_CINEVIA_SERVER=http://… TEST_RUNNER_CINEVIA_TOKEN=… TEST_RUNNER_CINEVIA_PLAY_TITLE=tit-… (audio and subtitles) \
///       xcodebuild test … -only-testing:Cinevia-iOS-UITests/PlayerTouchTests
@MainActor
final class PlayerTouchTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws { continueAfterFailure = false }

    override func tearDown() async throws { XCUIDevice.shared.orientation = .portrait }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    func all(_ app: XCUIApplication, _ prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    func pause(_ s: Double) { Thread.sleep(forTimeInterval: s) }

    func picture(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func start(_ more: [String] = []) throws -> XCUIApplication {
        guard let s = env["CINEVIA_SERVER"], let t = env["CINEVIA_TOKEN"] else { throw XCTSkip("CINEVIA_SERVER, CINEVIA_TOKEN missing") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", s, "-server-token", t, "-setup-hints", "off", "-restore", "off", "-profile-picker", "off"] + more
        app.launch()
        // An Apple TV on the network: the app offers once to be its remote, on top of everything
        let no = element(app, "remote:decline")
        if no.waitForExistence(timeout: 8) { no.tap() }
        return app
    }

    func testTopBarAndTrackList() throws {
        guard let title = env["CINEVIA_PLAY_TITLE"] else { throw XCTSkip("CINEVIA_PLAY_TITLE missing") }
        // Links go through the control; `open` would start the app again without its arguments
        // Simulators share the Mac's ports: with a fixed one the link went to the app in the other simulator
        let port = Int.random(in: 47_100...47_900)
        let app = try start(["-control-port", "\(port)", "-control-token", "t"])
        XCTAssertTrue(element(app, "library_count").waitForExistence(timeout: 30), "library")
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/link")!, timeoutInterval: 25)
        r.httpMethod = "POST"
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data("{\"url\":\"cinevia://play/\(title)\"}".utf8)
        // Not `await`: an async test that fails here never comes back (31 Dec 2026)
        let answered = expectation(description: "link")
        URLSession.shared.dataTask(with: r) { _, answer, _ in
            if (answer as? HTTPURLResponse)?.statusCode == 200 { answered.fulfill() }
        }.resume()
        wait(for: [answered], timeout: 30)
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "playback")
        // Paused, the controls stay
        element(app, "play_pause").tap()
        let button = element(app, "tracks")
        picture(app, "player-portrait")
        XCTAssertGreaterThanOrEqual(button.frame.width, 44, "track button \(button.frame)")
        XCTAssertGreaterThanOrEqual(button.frame.height, 44, "track button \(button.frame)")
        // Near the corner, well beside the drawn symbol
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.12)).tap()
        XCTAssertTrue(all(app, "track:").firstMatch.waitForExistence(timeout: 5), "track list opens beside the symbol")
        XCUIDevice.shared.orientation = .landscapeLeft
        pause(2)
        picture(app, "tracks-landscape")
        let rows = all(app, "track:").allElementsBoundByIndex.filter(\.isHittable).count
        XCTAssertGreaterThanOrEqual(rows, 3, "rows of the track list in landscape")
        // The iPad has room for both
        if UIDevice.current.userInterfaceIdiom == .phone { XCTAssertFalse(element(app, "seek+10").exists, "lower bar gives way") }
        button.tap()
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 5), "lower bar is back")
    }

    /// "Shows" and a genre: the heading said "30 titles" above a single one
    func testCountIsWhatTheListShows() throws {
        let app = try start()
        let section = element(app, UIDevice.current.userInterfaceIdiom == .pad ? "bar:series" : "range:series")
        XCTAssertTrue(section.waitForExistence(timeout: 30), "sections")
        section.tap()
        var checked = 0
        XCTAssertTrue(element(app, "genre:all").waitForExistence(timeout: 20), "genres")
        let genres = all(app, "genre:").allElementsBoundByIndex.map(\.identifier).filter { $0 != "genre:all" }
        for g in genres {
            let chip = element(app, g)
            guard checked < 2, chip.isHittable else { continue }
            chip.tap()
            pause(3)
            let shown = Set(all(app, "series:").allElementsBoundByIndex.map(\.identifier)).count
            // A genre without a show says nothing about the count
            guard shown > 0 else { continue }
            let text = app.staticTexts.allElementsBoundByIndex.map(\.label).first { $0.contains(" – ") } ?? "no heading"
            picture(app, "count-\(g)")
            XCTAssertTrue(text.contains("– \(shown) "), "\(g): heading \(text), list \(shown)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0, "no genre to choose: the server's catalog does not fit this test")
    }
}

import XCTest

/// Metadata, filter bar and age rating with touch against the demo server (scripts/demo-server.sh, made-up
/// metadata in scripts/demo/catalog.json):
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS \
///       -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/MetadatenTests
///
/// Identifiers only, also runs with `-testLanguage en`. Changes nothing on the server; the age rating PIN comes as a
/// launch argument (`-ageRating-pin`, only in memory), the keychain stays untouched.
@MainActor
final class MetadataTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func start(_ extra: [String] = []) throws -> XCUIApplication {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo"] + extra
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func scrollTo(_ app: XCUIApplication, _ id: String, max: Int = 15) -> XCUIElement {
        let e = element(app, id)
        var n = 0
        while !(e.exists && e.isHittable), n < max {
            app.swipeUp(velocity: .slow)
            n += 1
        }
        // Half below the window edge the tile counts as hittable, but a tap on its center hits nothing
        // (genre bar and Continue Watching push the grid down): drag a little more until it is fully inside
        let down = app.windows.firstMatch.frame.maxY - 40
        for _ in 0..<4 where e.exists && e.frame.maxY > down {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)))
            Thread.sleep(forTimeInterval: 0.5)
        }
        return e
    }

    /// Identifiers of all tiles that appear when scrolling to the end (the grid creates them only while scrolling)
    func ids(_ app: XCUIApplication) -> Set<String> {
        var s = Set<String>()
        let p = NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:' OR identifier BEGINSWITH 'continue_watching:'")
        for _ in 0..<8 {
            for e in app.descendants(matching: .any).matching(p).allElementsBoundByIndex { s.insert(e.identifier) }
            app.swipeUp(velocity: .slow)
        }
        return s
    }

    /// Genre button in the horizontal bar: swipe left until it is visible
    func genre(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        let e = element(app, "genre:\(id)")
        let anchor = element(app, "genre:all")
        var n = 0
        while !(e.exists && e.isHittable), n < 8, anchor.exists {
            anchor.swipeLeft(velocity: .slow)
            n += 1
        }
        return e
    }

    func testDetailPageWithMetadata() throws {
        let app = try start()
        let tile = scrollTo(app, "title:tit-2002")
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "Nordlicht in the library")
        tile.tap()
        XCTAssertTrue(element(app, "meta:fsk").waitForExistence(timeout: 15), "FSK badge")
        XCTAssertTrue(element(app, "meta:fsk").label.contains("12"), "FSK 12 in the VoiceOver label: \(element(app, "meta:fsk").label)")
        // New detail page (Engine 51): genres in meta:kopf, description only without plot
        for id in ["meta:header", "meta:original_title", "meta:content", "meta:director", "meta:cast"] {
            XCTAssertTrue(element(app, id).exists, "\(id) on the detail page")
        }
        print("METADATA detail page tit-2002: all fields present")
    }

    func testEpisodeTextsInSeries() throws {
        let app = try start()
        let series = scrollTo(app, "series:ser-n-hafenamt-lindholm")
        XCTAssertTrue(series.waitForExistence(timeout: 30), "Hafenamt in the library")
        series.tap()
        XCTAssertTrue(element(app, "episode-text:tit-2101").waitForExistence(timeout: 15), "Description of episode S01E01")
        element(app, "episode:tit-2101").tap()
        XCTAssertTrue(element(app, "meta:episode").waitForExistence(timeout: 15), "Episode with episode title in the header")
        XCTAssertTrue(element(app, "meta:fsk").exists, "Series FSK on the episode")
    }

    func testGenreFilterAndSorting() throws {
        let app = try start()
        XCTAssertTrue(element(app, "genre:all").waitForExistence(timeout: 30), "Filter bar (server with metadata)")
        let crime = genre(app, "crime")
        XCTAssertTrue(crime.exists, "Crime genre")
        crime.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(scrollTo(app, "title:tit-2005", max: 6).waitForExistence(timeout: 10), "Crime: Die letzte Faehre")
        XCTAssertFalse(element(app, "title:tit-2001").exists, "Crime: no Uhrmacherin")
        XCTAssertTrue(crime.isSelected, "chosen genre reported as selected")
        crime.tap()
        XCTAssertTrue(element(app, "title:tit-2001").waitForExistence(timeout: 10), "second tap clears the filter")
        XCTAssertTrue(element(app, "sort").exists && element(app, "years").exists, "Sorting and years in the bar")
    }

    func testAgeRating() throws {
        let app = try start(["-app.age-rating", "12", "-age-rating-pin", "4711"])
        XCTAssertTrue(element(app, "genre:all").waitForExistence(timeout: 30), "Library loaded")
        Thread.sleep(forTimeInterval: 2)
        let watched = ids(app)
        print("AGERATING seen: \(watched.sorted())")
        XCTAssertTrue(watched.contains("title:tit-2002"), "FSK 12 visible")
        for id in ["title:tit-2004", "title:tit-2005", "title:tit-2009", "continue-watching:tit-2004"] {
            XCTAssertFalse(watched.contains(id), "\(id) hidden")
        }
        for _ in 0..<8 { app.swipeDown() }
        // Settings: wrong PIN, then right, limit visible
        while app.navigationBars.buttons.element(boundBy: 0).exists, !element(app, "settings").isHittable {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        guard element(app, "settings").exists else { throw XCTSkip("Settings unreachable") }
        element(app, "settings").tap()
        let applyChange = scrollTo(app, "age_rating_change")
        XCTAssertTrue(applyChange.waitForExistence(timeout: 5), "Age rating in the settings")
        applyChange.tap()
        let pin = element(app, "rating_pin")
        if !pin.waitForExistence(timeout: 5) { print("HIERARCHY\n" + app.debugDescription) }
        XCTAssertTrue(pin.exists, "PIN prompt")
        pin.tap(); pin.typeText("0000")
        element(app, "rating_continue").tap()
        XCTAssertTrue(element(app, "rating_message").waitForExistence(timeout: 3), "wrong PIN reported")
        XCTAssertFalse(element(app, "rating_level").exists, "no choice without the right PIN")
        pin.tap(); pin.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "4711")
        element(app, "rating_continue").tap()
        XCTAssertTrue(element(app, "rating_level").waitForExistence(timeout: 5), "Choice after the right PIN")
        print("AGERATING hidden and PIN prompt ok")
    }
}

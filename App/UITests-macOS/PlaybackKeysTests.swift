import XCTest

/// Playback with the keyboard on the Mac (Playback menu): space, arrows (+/- skip step), Shift+arrow 60 s (both with
/// the "+10 s" or "+60 s" indicator like the double tap on iOS), Command+arrow chapter, F full screen, Esc first leaves full screen, then
/// playback; Option-Cmd-K (and the Help menu) shows the keyboard shortcuts. scripts/key-hold-check.sh checks holding. Positions via the app's control API (get_state).
///
///     TEST_RUNNER_CINEVIA_SEEK_MEDIA=$PWD/build/seek/long.mkv xcodebuild test -project Cinevia.xcodeproj \
///       -scheme Cinevia-macOS -destination 'platform=macOS' -only-testing:Cinevia-macOS-UITests/PlaybackKeysTests
@MainActor
final class PlaybackKeysTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_898

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func readInto(_ path: String) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var data: Data?
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 15)
        return try XCTUnwrap(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, path)
    }

    func state() throws -> [String: Any] {
        Thread.sleep(forTimeInterval: 1.1) // get_state is throttled to one call per second
        return try readInto("/state")
    }

    func position() throws -> Double { try XCTUnwrap(state()["position"] as? Double) }

    /// Skip indicator ("+10 s" at the side, for 1.2 s) right after the key: text and gesture from get_view
    func sprung() throws -> String {
        let e = (try readInto("/view")["elements"] as? [[String: Any]])?.first { $0["id"] as? String == "double_tap" }
        return "\(e?["text"] ?? "-") \(e?["details"] ?? "-")"
    }

    func testKeysDuringPlayback() throws {
        guard let medium = env["CINEVIA_SEEK_MEDIA"] else { throw XCTSkip("CINEVIA_SEEK_MEDIA missing (build/seek/long.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-open", medium, "-control-port", String(port), "-control-token", "t", "-setup-hints", "off"]
        app.launch()
        app.activate()
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "Playback")
        Thread.sleep(forTimeInterval: 1)

        // Playback menu with all actions
        let menu = app.menuBars.menuBarItems["Wiedergabe"].exists ? app.menuBars.menuBarItems["Wiedergabe"] : app.menuBars.menuBarItems["Playback"]  // language-check: german-data (German menu)
        XCTAssertTrue(menu.exists, "Playback menu")
        menu.click()
        let points = app.menuBars.menuItems.allElementsBoundByIndex.map(\.title).filter { !$0.isEmpty }
        print("KEYS menu: \(points)")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertGreaterThanOrEqual(points.count, 12, "Menu items: \(points)")

        // Space: pause and resume
        app.typeKey(" ", modifierFlags: [])
        let z1 = try state()
        print("KEYS space: \(z1["status"] ?? "-")")
        XCTAssertEqual(z1["status"] as? String, "paused", "Space pauses")
        app.typeKey(" ", modifierFlags: [])
        XCTAssertEqual(try state()["status"] as? String, "playing", "Space resumes")

        // Arrow right/left: +/- 10 s
        let p0 = try position()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertEqual(try sprung(), "+10 s Sprung per taste", "Skip indicator as with the double tap")
        let p1 = try position()
        print("KEYS right: \(p0) -> \(p1)")
        XCTAssertEqual(p1 - p0, 11, accuracy: 3, "Arrow right +10 s")
        app.typeKey(.leftArrow, modifierFlags: [])
        let p2 = try position()
        print("KEYS left: \(p1) -> \(p2)")
        XCTAssertEqual(p2 - p1, -9, accuracy: 3, "Arrow left -10 s")

        // Shift+arrow: 60 s
        app.typeKey(.rightArrow, modifierFlags: .shift)
        XCTAssertEqual(try sprung(), "+60 s Sprung per taste_umschalt", "Skip indicator with Shift")
        let p3 = try position()
        print("KEYS Shift right: \(p2) -> \(p3)")
        XCTAssertEqual(p3 - p2, 61, accuracy: 3, "Shift+arrow right +60 s")

        // Holding (accelerated) needs real key events, which the test run must not send:
        // scripts/key-hold-check.sh
        let p4 = p3
        // Command+arrow left: start of the current chapter (60 s grid)
        app.typeKey(.leftArrow, modifierFlags: .command)
        let p5 = try position()
        print("KEYS chapter back: \(p4) -> \(p5)")
        XCTAssertEqual(p5, (p4 / 60).rounded(.down) * 60 + 1.5, accuracy: 3, "Command+arrow left: chapter start")

        // F: full screen, Esc leaves it (playback stays), Esc ends playback
        let window = app.windows.firstMatch
        let before = window.frame
        app.typeKey("f", modifierFlags: [])
        Thread.sleep(forTimeInterval: 2)
        print("KEYS full screen: \(before) -> \(window.frame)")
        XCTAssertGreaterThan(window.frame.width, before.width, "F: full screen")
        app.typeKey(.escape, modifierFlags: [])
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(window.frame.width, before.width, accuracy: 2, "Esc leaves full screen")
        XCTAssertTrue(element(app, "play_pause").exists, "Playback stays open")

        // Cmd-?: keyboard shortcuts
        // Option-Cmd-K: keyboard shortcuts (Cmd-? belongs to macOS and opens the Help menu), then via the Help menu
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(element(app, "shortcut_done").waitForExistence(timeout: 3), "Option-Cmd-K shows the keyboard shortcuts")
        let lines = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'shortcut:'")).count
        print("KEYS overview: \(lines) rows")
        XCTAssertGreaterThanOrEqual(lines, 12, "Rows of the overview")
        element(app, "shortcut_done").click()
        XCTAssertTrue(element(app, "shortcut_done").waitForNonExistence(timeout: 3))
        let help = app.menuBars.menuBarItems["Hilfe"].exists ? app.menuBars.menuBarItems["Hilfe"] : app.menuBars.menuBarItems["Help"]
        help.click()
        let point = app.menuBars.menuItems["Tastaturkürzel"].exists ? app.menuBars.menuItems["Tastaturkürzel"] : app.menuBars.menuItems["Keyboard Shortcuts"]  // language-check: german-data (German menu)
        point.click()
        XCTAssertTrue(element(app, "shortcut_done").waitForExistence(timeout: 3), "Help > Keyboard Shortcuts")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(element(app, "shortcut_done").waitForNonExistence(timeout: 3), "Return closes the overview")

        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element(app, "play_pause").waitForNonExistence(timeout: 5), "Esc ends playback")
    }
}

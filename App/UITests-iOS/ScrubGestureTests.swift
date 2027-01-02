import XCTest

/// Scrubbing on the picture (iPhone, iPad): double tap right/left +/- skip step with a "+10 s" indicator, two double taps
/// add up; a horizontal swipe scrubs with preview (full width 5 minutes); double and triple tap in the center of the
/// picture do not scrub (the triple tap belongs to the A/B comparison); a tap shows and hides the bar. Medium as on tvOS (build/seek/long.mkv, 5 minutes). Positions via the control API (get_state).
///
///     TEST_RUNNER_CINEVIA_SEEK_MEDIA=$PWD/build/seek/long.mkv xcodebuild test -project Cinevia.xcodeproj \
///       -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/ScrubGestureTests
@MainActor
final class ScrubGestureTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_895

    override func setUp() async throws {
        continueAfterFailure = false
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

    func position() throws -> Double {
        Thread.sleep(forTimeInterval: 1.1) // get_state is throttled to one call per second
        return try XCTUnwrap(readInto("/state")["position"] as? Double)
    }

    func touchSurface() throws -> String {
        let a = try readInto("/view")
        let e = (a["elements"] as? [[String: Any]])?.first { $0["id"] as? String == "touch_surface" }
        return "\(e?["details"] ?? "-")"
    }

    func testDoubleTapAndSwipe() throws {
        guard let medium = env["CINEVIA_SEEK_MEDIA"] else { throw XCTSkip("CINEVIA_SEEK_MEDIA missing (build/seek/long.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-open", medium, "-control-port", String(port), "-control-token", "t", "-setup-hints", "off"]
        app.launch()
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "Playback")
        // Without the bar, so that no button is under the finger
        XCTAssertTrue(element(app, "play_pause").waitForNonExistence(timeout: 15), "Bar fades out")
        let window = app
        let right = window.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        let links = window.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))

        // Double tap right: +10 s, indicator on the right side; twice: +20 s
        let p0 = try position()
        right.doubleTap()
        let display = try readInto("/view")["elements"].map { "\($0)".contains("double_tap") } ?? false
        let p1 = try position()
        print("GESTURES indicator: \(display), bar: \(element(app, "play_pause").exists), \(p0) -> \(p1), window \(window.frame), \(try touchSurface())")
        XCTAssertTrue(display, "Indicator on double tap")
        print("GESTURES double tap right: \(p0) -> \(p1) \(try touchSurface())")
        XCTAssertEqual(p1 - p0, 11, accuracy: 3, "Double tap right +10 s")
        XCTAssertFalse(element(app, "play_pause").exists, "Double tap does not bring up the bar")
        right.doubleTap()
        Thread.sleep(forTimeInterval: 0.4)
        right.doubleTap()
        let elements = try readInto("/view")["elements"] as? [[String: Any]] ?? []
        let sum = elements.first { $0["id"] as? String == "double_tap" }?["text"] as? String ?? ""
        let p2 = try position()
        print("GESTURES twice right: \(p1) -> \(p2), indicator \(sum)")
        XCTAssertEqual(p2 - p1, 21, accuracy: 3, "two double taps +20 s")
        XCTAssertTrue(sum.contains("20"), "Indicator adds up: \(sum)")

        // Double tap left: -10 s
        Thread.sleep(forTimeInterval: 1)
        links.doubleTap()
        let p3 = try position()
        print("GESTURES double tap left: \(p2) -> \(p3)")
        XCTAssertEqual(p3 - p2, -9, accuracy: 3, "Double tap left -10 s")

        // Swipe from 30 % to 70 % of the width: +2 minutes (full width 5 minutes)
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        let after = window.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: after, withVelocity: .slow, thenHoldForDuration: 0.3)
        let p4 = try position()
        print("GESTURES swipe: \(p3) -> \(p4) \(try touchSurface())")
        XCTAssertEqual(p4 - p3, 121, accuracy: 15, "Swipe over 40 % of the width: +2 min")
        XCTAssertFalse(element(app, "seek_preview").exists, "Preview gone after release")

        // Center of the picture: double tap and triple tap (A/B comparison in test mode) do not scrub and show no skip
        let middle = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        Thread.sleep(forTimeInterval: 1.5)
        let p5 = try position()
        middle.doubleTap()
        let withoutJump = !((try readInto("/view")["elements"] as? [[String: Any]])?.contains { $0["id"] as? String == "double_tap" } ?? false)
        XCTAssertTrue(withoutJump, "Double tap in the center shows no skip")
        middle.doubleTap()
        middle.tap()
        let p6 = try position()
        print("GESTURES center double and triple tap: \(p5) -> \(p6) \(try touchSurface())")
        XCTAssertEqual(p6 - p5, 2.2, accuracy: 2.5, "Center does not scrub (only time advances)")
        // Triple tap did not bring up the bar; if it did (simulator too slow): let it fade out
        _ = element(app, "play_pause").waitForNonExistence(timeout: 6)
        Thread.sleep(forTimeInterval: 1)

        // One tap: bar on, another one: off
        middle.tap()
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 3), "Tap brings up the bar")
        Thread.sleep(forTimeInterval: 0.8)
        middle.tap()
        XCTAssertTrue(element(app, "play_pause").waitForNonExistence(timeout: 3), "second tap hides it")
    }

    /// iPad with keyboard: the same commands as on the Mac (iPadOS menu bar)
    func testKeyboardOnIPad() throws {
        guard let medium = env["CINEVIA_SEEK_MEDIA"] else { throw XCTSkip("CINEVIA_SEEK_MEDIA missing (build/seek/long.mkv)") }
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("iPad only") }
        let app = XCUIApplication()
        app.launchArguments = ["-open", medium, "-control-port", String(port), "-control-token", "t", "-setup-hints", "off"]
        app.launch()
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "Playback")
        Thread.sleep(forTimeInterval: 1)
        app.typeKey(" ", modifierFlags: [])
        let z = try readInto("/state")
        print("GESTURES iPad space: \(z["status"] ?? "-")")
        XCTAssertEqual(z["status"] as? String, "paused", "Space pauses")
        let p0 = try position()
        app.typeKey(.rightArrow, modifierFlags: [])
        let p1 = try position()
        print("GESTURES iPad right: \(p0) -> \(p1)")
        XCTAssertEqual(p1 - p0, 10, accuracy: 1.5, "Arrow right +10 s (paused)")
        app.typeKey(.rightArrow, modifierFlags: .shift)
        let p2 = try position()
        print("GESTURES iPad Shift right: \(p1) -> \(p2)")
        XCTAssertEqual(p2 - p1, 60, accuracy: 1.5, "Shift+arrow +60 s")
        app.typeKey(.escape, modifierFlags: [])
        let esc = element(app, "play_pause").waitForNonExistence(timeout: 3)
        print("GESTURES iPad Esc: \(esc ? "ended" : "nothing")")
        if !esc { app.typeKey(".", modifierFlags: .command) }
        XCTAssertTrue(element(app, "play_pause").waitForNonExistence(timeout: 5), "Esc or Cmd-. ends playback")
        app.typeKey("k", modifierFlags: [.command, .option])
        XCTAssertTrue(element(app, "shortcut_done").waitForExistence(timeout: 3), "Option-Cmd-K: keyboard shortcuts")
        element(app, "shortcut_done").tap()
        XCTAssertTrue(element(app, "shortcut_done").waitForNonExistence(timeout: 3))
    }
}

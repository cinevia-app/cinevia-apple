import XCTest

/// Scrubbing with the touch surface (Siri Remote) on a 5-minute medium with 5 chapters (build/seek/long.mkv):
/// click right/left +/-10 s, holding right scrubs with acceleration (preview); down opens the chapter bar, in it the
/// arrows move the focus (current chapter first), Down leads to its sections, click jumps, Up closes. Positions via the app's control API (get_state).
/// XCUIRemote cannot swipe; run X on the device checks that.
///
///     (see docs/device-test.md, run X: ffmpeg creates build/seek/long.mkv)
///     TEST_RUNNER_CINEVIA_SEEK_MEDIA=$PWD/build/seek/long.mkv xcodebuild test … -only-testing:Cinevia-tvOS-UITests/SeekTests
@MainActor
final class SeekTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_896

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

    /// A film starts without the control bar: ask the app instead of waiting for a button
    func waitUntilPlaying() {
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 1.1)
            if (try? readInto("/state")["status"] as? String) == "playing" { return }
        }
        XCTFail("Playback")
    }

    func position() throws -> Double {
        Thread.sleep(forTimeInterval: 1.1) // get_state is throttled to one call per second
        return try XCTUnwrap(readInto("/state")["position"] as? Double)
    }

    /// App view: details of the touchflaeche element
    func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    func touchSurface() throws -> String {
        let a = try readInto("/view")
        let e = (a["elements"] as? [[String: Any]])?.first { $0["id"] as? String == "touch_surface" }
        return "\(e?["text"] ?? "-") \(e?["details"] ?? "")"
    }

    /// Until the control bar disappears by itself (then the touch surface scrubs)
    func waitWithoutBar(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "play_pause").waitForNonExistence(timeout: 15), "Control bar fades out")
        Thread.sleep(forTimeInterval: 0.5)
    }

    func testClickHoldAndChapters() throws {
        guard let medium = env["CINEVIA_SEEK_MEDIA"] else { throw XCTSkip("CINEVIA_SEEK_MEDIA missing (build/seek/long.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-open", medium, "-control-port", String(port), "-control-token", "t", "-setup-hints", "off"]
        app.launch()
        waitUntilPlaying()
        waitWithoutBar(app)
        print("SCRUB touch surface: \(try touchSurface())")

        // Click right: +10 s, click left: -10 s
        let p0 = try position()
        remote.press(.right)
        let p1 = try position()
        print("SCRUB click right: \(p0) -> \(p1), \(try touchSurface())")
        XCTAssertEqual(p1 - p0, 11, accuracy: 3, "Click right skips 10 s forward")
        XCTAssertFalse(element(app, "play_pause").exists, "Click does not bring up the bar")
        remote.press(.left)
        let p2 = try position()
        print("SCRUB click left: \(p1) -> \(p2)")
        XCTAssertEqual(p2 - p1, -9, accuracy: 3, "Click left skips 10 s back")

        // The jump says where it leads, adds up, disappears by itself; no card with picture
        XCTAssertTrue(element(app, "jump_indicator").waitForNonExistence(timeout: 5))
        remote.press(.right)
        remote.press(.right)
        XCTAssertTrue(element(app, "jump_indicator").waitForExistence(timeout: 2), "Line with the target")
        XCTAssertFalse(element(app, "jump_card").exists)
        let line = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        line.name = "jump-indicator"
        line.lifetime = .keepAlways
        add(line)
        XCTAssertTrue(element(app, "jump_indicator").label.contains("20"), element(app, "jump_indicator").label)
        XCTAssertTrue(element(app, "jump_indicator").waitForNonExistence(timeout: 5), "gone once the film goes on")
        remote.press(.left)
        remote.press(.left)
        XCTAssertTrue(element(app, "jump_indicator").waitForNonExistence(timeout: 6))

        // Hold right 3.5 s: 0.5 s until recognized, then 30/s, from 1.5 s 60/s, from 3 s 120/s -> a bit over 100 s
        remote.press(.right, forDuration: 3.5)
        let p3 = try position()
        print("SCRUB hold right: \(p2) -> \(p3), \(try touchSurface())")
        XCTAssertGreaterThan(p3 - p2, 60, "Holding scrubs with acceleration")

        // Chapter bar (down): focus on the current chapter, arrow right moves it (does not scrub), click jumps
        remote.press(.down)
        XCTAssertTrue(element(app, "chapter:1").waitForExistence(timeout: 5), "Chapter bar")
        Thread.sleep(forTimeInterval: 0.6)
        let running = Int((p3 / 60).rounded(.down)) + 1
        XCTAssertEqual(focus(app), "chapter:\(running)", "Focus on the current chapter")
        XCTAssertEqual(try touchSurface().hasPrefix("off"), true, "with the chapter bar open the touch surface does not scrub")
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(focus(app), "chapter:\(running + 1)", "Arrow right: next chapter in focus")
        // Down: the sections of this chapter, first one first; Back leads to the chapter, not out of the panel
        remote.press(.down)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(focus(app), "section:1", "Down: first section")
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(focus(app), "section:2")
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(focus(app), "chapter:\(running + 1)", "Back: the chapter the sections belong to")
        remote.press(.select)
        let p4 = try position()
        print("SCRUB chapter selected: \(p3) -> \(p4) (expected from \(running * 60))")
        XCTAssertEqual(p4, Double(running * 60) + 1.5, accuracy: 2.5, "Click jumps to the selected chapter")
        XCTAssertTrue(element(app, "chapter:1").waitForNonExistence(timeout: 3), "Chapter bar closed after the choice")
        // Up closes the panel again, as Down opened it
        XCTAssertTrue(element(app, "play_pause").waitForNonExistence(timeout: 15), "opened from the film: back in the film")
        remote.press(.down)
        XCTAssertTrue(element(app, "chapter:1").waitForExistence(timeout: 5), "Chapter bar again")
        Thread.sleep(forTimeInterval: 0.6)
        remote.press(.up)
        XCTAssertTrue(element(app, "chapter:1").waitForNonExistence(timeout: 3), "Up closes")
        // Afterwards the touch surface has the focus again: click right scrubs
        XCTAssertTrue(element(app, "play_pause").waitForNonExistence(timeout: 15), "without bar")
        let p5 = try position()
        remote.press(.right)
        let p6 = try position()
        print("SCRUB after chapter click right: \(p5) -> \(p6)")
        XCTAssertEqual(p6 - p5, 11, accuracy: 3, "Touch surface scrubs again")
    }
}

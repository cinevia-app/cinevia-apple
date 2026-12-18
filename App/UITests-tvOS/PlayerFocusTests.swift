import XCTest

/// Arrows in the player (Siri Remote): with the control bar visible the arrows move the focus between the buttons, with
/// the track list open into the list; without the bar the touch surface scrubs (SeekTests). Medium as in SeekTests
/// (build/seek/long.mkv, 5 minutes with chapters).
///
///     TEST_RUNNER_CINEVIA_SEEK_MEDIA=$PWD/build/seek/long.mkv xcodebuild test … -only-testing:Cinevia-tvOS-UITests/PlayerFocusTests
@MainActor
final class PlayerFocusTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_897

    override func setUp() async throws {
        continueAfterFailure = false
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

    func pressKey(_ app: XCUIApplication, _ key: XCUIRemote.Button) -> String {
        remote.press(key)
        Thread.sleep(forTimeInterval: 0.6)
        return focus(app)
    }

    func start() throws -> XCUIApplication {
        guard let medium = env["CINEVIA_SEEK_MEDIA"] else { throw XCTSkip("CINEVIA_SEEK_MEDIA missing (build/seek/long.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-open", medium, "-control-port", String(port), "-control-token", "t", "-setup-hints", "off"]
        app.launch()
        XCTAssertTrue(element(app, "back").waitForExistence(timeout: 30), "Playback")
        return app
    }

    /// Move the focus to an element with arrows (at most `max` presses)
    @discardableResult
    func setFocus(_ app: XCUIApplication, _ target: String, with keys: [XCUIRemote.Button], max: Int = 12) -> [String] {
        var method = [focus(app)]
        var n = 0
        while method.last != target, n < max {
            method.append(pressKey(app, keys[n % keys.count]))
            n += 1
        }
        return method
    }

    /// Pause: the bar stays, arrows move between the buttons (header row and transport row)
    func testArrowsInControlBar() throws {
        let app = try start()
        Thread.sleep(forTimeInterval: 1)
        remote.press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        let f0 = focus(app)
        print("PLAYERFOCUS after pause: \(f0)")
        XCTAssertFalse(f0.isEmpty, "a button has the focus")
        // Down into the transport row, then right up to +60
        let downward = pressKey(app, .down)
        print("PLAYERFOCUS down: \(downward)")
        XCTAssertTrue(downward.hasPrefix("seek") || downward == "play_pause", "down into the transport row: \(downward)")
        let links = setFocus(app, "seek-60", with: [.left], max: 5)
        print("PLAYERFOCUS left: \(links)")
        XCTAssertEqual(links.last, "seek-60", "left up to -60: \(links)")
        let right = (0..<4).map { _ in pressKey(app, .right) }
        print("PLAYERFOCUS right: \(right)")
        XCTAssertEqual(right, ["seek-10", "play_pause", "seek+10", "seek+60"], "right through the transport row")
        // Up into the header row, there left up to Back
        let high = setFocus(app, "back", with: [.up, .left, .left, .left, .left, .left, .left], max: 10)
        print("PLAYERFOCUS up: \(high)")
        XCTAssertEqual(high.last, "back", "up and left up to Back: \(high)")
    }

    /// Track list: tracks button, click, down into the list
    func testArrowsInTrackList() throws {
        let app = try start()
        Thread.sleep(forTimeInterval: 1)
        remote.press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        let hin = setFocus(app, "tracks", with: [.up, .right, .right, .right, .right, .right, .right], max: 10)
        print("PLAYERFOCUS to tracks: \(hin)")
        XCTAssertEqual(hin.last, "tracks")
        remote.press(.select)
        XCTAssertTrue(element(app, "track:1").waitForExistence(timeout: 5), "Track list")
        Thread.sleep(forTimeInterval: 0.6)
        let inList = focus(app)
        print("PLAYERFOCUS in the list: \(inList)")
        XCTAssertTrue(inList.hasPrefix("track:"), "Focus in the track list: \(inList)")
        let next = pressKey(app, .down)
        print("PLAYERFOCUS next: \(next)")
        XCTAssertNotEqual(next, inList, "down moves the focus in the list")
        let back = pressKey(app, .up)
        print("PLAYERFOCUS up again: \(back)")
        XCTAssertEqual(back, inList, "up back to the track")
        remote.press(.menu)
        XCTAssertTrue(element(app, "track:1").waitForNonExistence(timeout: 5), "Menu closes the list")
        XCTAssertTrue(element(app, "back").exists, "Playback stays open")
    }

    /// Without bar: the touch surface has the focus; up brings the bar, then the focus is on a button
    func testWithoutBarAndBack() throws {
        let app = try start()
        XCTAssertTrue(element(app, "back").waitForNonExistence(timeout: 15), "Bar fades out")
        Thread.sleep(forTimeInterval: 0.5)
        let without = focus(app)
        print("PLAYERFOCUS without bar: \(without)")
        remote.press(.up)
        XCTAssertTrue(element(app, "back").waitForExistence(timeout: 3), "up brings the bar")
        Thread.sleep(forTimeInterval: 0.8)
        let f = focus(app)
        print("PLAYERFOCUS after up: \(f)")
        XCTAssertFalse(f.isEmpty, "Button with focus")
        let r = pressKey(app, .right)
        print("PLAYERFOCUS right: \(r)")
        XCTAssertNotEqual(r, f, "right moves the focus")
    }
}

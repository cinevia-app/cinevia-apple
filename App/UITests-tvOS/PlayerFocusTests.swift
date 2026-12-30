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
        try waitUntilPlaying()
        return app
    }

    func waitUntilPlaying() throws {
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 1.1)
            if (try? answer("state")["status"] as? String) == "playing" { return }
        }
        XCTFail("Playback")
    }

    /// A film starts without the control bar: the first one, and one started from the beginning while another was running
    func testStartsWithoutBar() throws {
        let app = try start()
        XCTAssertFalse(element(app, "play_pause").exists, "no bar at the first start")
        remote.press(.up)
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 3), "the remote brings the bar")
        // The same film again, with the bar still on screen
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/playback")!, timeoutInterval: 60)
        r.httpMethod = "POST"
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["address": URL(fileURLWithPath: env["CINEVIA_SEEK_MEDIA"]!).absoluteString])
        var status = 0
        let done = expectation(description: "playback")
        URLSession.shared.dataTask(with: r) { d, a, _ in
            status = (a as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 { print("START \(status) \(d.map { String(decoding: $0, as: UTF8.self) } ?? "-")") }
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 60)
        XCTAssertEqual(status, 200)
        for _ in 0..<8 {
            XCTAssertFalse(element(app, "play_pause").exists, "no bar at the second start")
            Thread.sleep(forTimeInterval: 0.2)
        }
        // Pause still shows it
        remote.press(.playPause)
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 3), "Pause shows the bar")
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

    func position() throws -> Double {
        Thread.sleep(forTimeInterval: 1.1) // get_state is throttled to one call per second
        return try XCTUnwrap(answer("state")["position"] as? Double)
    }

    /// What the player fetches in advance
    func jumpTargets() throws -> [String] {
        Thread.sleep(forTimeInterval: 0.6)
        return try XCTUnwrap(answer("diagnostics")["jump_targets"] as? [String])
    }

    func answer(_ path: String) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/\(path)")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var data: Data?
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 15)
        return try XCTUnwrap(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
    }

    /// Picture of the screen in the result (look of the panels)
    func picture(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Pause: the bar stays with the focus on Play/Pause; arrows move through the transport row, up to the timeline
    func testArrowsInControlBar() throws {
        let app = try start()
        Thread.sleep(forTimeInterval: 1)
        remote.press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(focus(app), "play_pause", "Focus on Play/Pause")
        let right = (0..<4).map { _ in pressKey(app, .right) }
        XCTAssertEqual(right, ["seek+10", "seek+60", "seek+300", "seek+1800"], "right through the transport row")
        let left = (0..<8).map { _ in pressKey(app, .left) }
        XCTAssertEqual(left, ["seek+300", "seek+60", "seek+10", "play_pause", "seek-10", "seek-60", "seek-300", "seek-1800"])
        XCTAssertEqual(pressKey(app, .up), "timeline", "up: timeline")
        picture("bar-timeline")
        // Searching: three times 30 s, the film stays; OK jumps
        let p0 = try position()
        for _ in 0..<3 { remote.press(.right) }
        XCTAssertTrue(element(app, "jump_card").waitForExistence(timeout: 3), "Card with the target")
        Thread.sleep(forTimeInterval: 1)
        picture("jump-card")
        remote.press(.select)
        XCTAssertTrue(element(app, "jump_card").waitForNonExistence(timeout: 3))
        XCTAssertEqual(try position() - p0, 90, accuracy: 1.5, "three steps of 30 s")
        XCTAssertTrue(element(app, "jump_back").exists, "Way back offered")
        // Searching and Back: nothing happens
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.3)
        remote.press(.menu)
        XCTAssertTrue(element(app, "jump_card").waitForNonExistence(timeout: 3), "Back cancels the search")
        XCTAssertEqual(try position() - p0, 90, accuracy: 1.5)
        XCTAssertTrue(element(app, "play_pause").exists, "Playback stays open")
    }

    /// Five quick presses on +1 min become one jump, "Back to …" undoes it
    func testQuickJumps() throws {
        let app = try start()
        Thread.sleep(forTimeInterval: 1)
        remote.press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(setFocus(app, "seek+60", with: [.right], max: 4).last, "seek+60")
        XCTAssertEqual(try jumpTargets().prefix(2), ["+60", "+120"], "the focused button is fetched in advance")
        let p0 = try position()
        for _ in 0..<4 { remote.press(.select) }
        XCTAssertFalse(element(app, "jump_card").exists, "no card, the timeline shows the target")
        XCTAssertFalse(element(app, "jump_indicator").exists, "no line while the bar is visible")
        XCTAssertEqual(try position() - p0, 240, accuracy: 1.5, "four times one minute")
        XCTAssertEqual(setFocus(app, "jump_back", with: [.down, .right, .right, .right, .right, .right, .right, .right, .right], max: 10).last, "jump_back")
        remote.press(.select)
        XCTAssertEqual(try position(), p0, accuracy: 1.5, "back where the jump started")
    }

    /// Every panel closes to the button it was opened with; scenes zoom in and out
    func testPanelsLeadBack() throws {
        let app = try start()
        Thread.sleep(forTimeInterval: 1)
        remote.press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(setFocus(app, "chapter_menu", with: [.down, .left, .left, .left, .left, .left], max: 8).last, "chapter_menu")
        remote.press(.select)
        XCTAssertTrue(element(app, "chapter:1").waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2.5)
        picture("chapters")
        remote.press(.menu)
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 3), "Bar is back")
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(focus(app), "chapter_menu", "Focus on the button it was opened with")
        XCTAssertEqual(pressKey(app, .right), "scenes")
        let p0 = try position()
        remote.press(.select)
        XCTAssertTrue(element(app, "scene:24").waitForExistence(timeout: 5), "24 scenes")
        Thread.sleep(forTimeInterval: 2.5)
        picture("scenes")
        XCTAssertEqual(focus(app), "scene:1", "where the film is")
        XCTAssertEqual(try jumpTargets().first, "0", "the scene in focus is fetched in advance")
        XCTAssertEqual(pressKey(app, .down), "scene:7")
        XCTAssertNotEqual(try jumpTargets().first, "0")
        remote.press(.select)
        Thread.sleep(forTimeInterval: 2)
        picture("scenes-zoomed")
        XCTAssertEqual(focus(app), "scene:1", "zoomed in")
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(focus(app), "scene:7", "zoomed out, on the same picture")
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(focus(app), "scenes", "Back to the button")
        XCTAssertEqual(try position(), p0, accuracy: 1.5, "looking around does not move the film")
        XCTAssertEqual(pressKey(app, .right), "sound")
        remote.press(.select)
        XCTAssertTrue(element(app, "sound_status").waitForExistence(timeout: 5), "Sound panel")
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(focus(app).hasPrefix("sound_track:"), "Focus on the current track: \(focus(app))")
        picture("sound")
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(focus(app), "sound")
        // Scene: zoom and OK jump there and play
        XCTAssertEqual(pressKey(app, .left), "scenes")
        remote.press(.select)
        XCTAssertTrue(element(app, "scene:24").waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        _ = pressKey(app, .down)
        remote.press(.select)
        Thread.sleep(forTimeInterval: 1)
        remote.press(.select)
        XCTAssertTrue(element(app, "scene:24").waitForNonExistence(timeout: 3))
        XCTAssertEqual(try position(), 75 + 1.5, accuracy: 3, "seventh of 24 parts of 5 minutes")
    }

    /// Track list: tracks button, click, down into the list
    func testArrowsInTrackList() throws {
        let app = try start()
        Thread.sleep(forTimeInterval: 1)
        remote.press(.playPause)
        Thread.sleep(forTimeInterval: 1)
        let hin = setFocus(app, "tracks", with: [.down, .right, .right, .right, .right, .right, .right], max: 10)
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
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(focus(app), "tracks", "Focus back on the button")
        XCTAssertTrue(element(app, "play_pause").exists, "Playback stays open")
    }

    /// Without bar: the touch surface has the focus; up brings the bar, then the focus is on a button
    func testWithoutBarAndBack() throws {
        let app = try start()
        XCTAssertTrue(element(app, "play_pause").waitForNonExistence(timeout: 15), "without bar")
        Thread.sleep(forTimeInterval: 0.5)
        let without = focus(app)
        print("PLAYERFOCUS without bar: \(without)")
        remote.press(.up)
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 3), "up brings the bar")
        Thread.sleep(forTimeInterval: 0.8)
        let f = focus(app)
        print("PLAYERFOCUS after up: \(f)")
        XCTAssertEqual(f, "play_pause", "Focus on Play/Pause")
        // Back hides the bar first, only then it ends the film
        remote.press(.menu)
        XCTAssertTrue(element(app, "play_pause").waitForNonExistence(timeout: 3), "Back hides the bar")
        remote.press(.up)
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 3), "film still open")
        Thread.sleep(forTimeInterval: 0.8)
        let r = pressKey(app, .right)
        print("PLAYERFOCUS right: \(r)")
        XCTAssertNotEqual(r, f, "right moves the focus")
    }
}

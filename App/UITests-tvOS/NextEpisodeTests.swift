import XCTest

/// Automatically on to the next episode against the demo server (10 s test media): Hafenamt Lindholm S01E01 ends,
/// card "Next episode in … s" with focus on "Play Now", after 10 s S01E02 starts by itself (its end shows the card for
/// S01E03), arrows up/down stay on the card, arrow right and click on "Cancel" cancels (playback stays open, focus in
/// the bar, the arrow moves it there). After the last episode of the season and with the setting off no card
/// appears. Everything with the remote (XCUIRemote), not via the control API.
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/NextEpisodeTests
@MainActor
final class NextEpisodeTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func start(_ title: String, _ extra: [String] = []) throws -> XCUIApplication {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-setup-hints", "off",
                               "-title", title, "-from", "0", "-control-port", "47894", "-control-token", "t"] + extra
        app.launch()
        return app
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

    /// get_next_episode via the app's control API
    func nextEpisode() throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:47894/api/v2/playback/next-episode")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var data: Data?
        let done = expectation(description: "next-episode")
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 15)
        return try XCTUnwrap(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
    }

    /// A film starts without the control bar: ask the app instead of waiting for a button
    func waitUntilPlaying() throws {
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 1.1)
            var r = URLRequest(url: URL(string: "http://127.0.0.1:47894/api/v2/state")!, timeoutInterval: 10)
            r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
            var data: Data?
            let done = expectation(description: "state")
            URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
            wait(for: [done], timeout: 15)
            let z = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            if z?["status"] as? String == "playing" { return }
        }
        XCTFail("Playback")
    }

    /// Texts of the card from a snapshot: the remaining time counts down every second; elements queried one by one
    /// (`allElementsBoundByIndex`) could disappear between counting and reading ("No matches found for Element at
    /// index 4", tvOS UI suite Engine 28).
    static func texts(_ e: XCUIElement) -> [String] {
        guard let s = try? e.snapshot() else { return [] }
        var r: [String] = []
        func walk(_ n: XCUIElementSnapshot) {
            if n.elementType == .staticText { r.append(n.label) }
            n.children.forEach(walk)
        }
        walk(s)
        return r
    }

    func testCardAndAutostart() throws {
        let app = try start("tit-2101")
        let map = element(app, "next_episode")
        XCTAssertTrue(map.waitForExistence(timeout: 40), "Card at the end of S01E01")
        let texts = Self.texts(map)
        print("NEXT_EPISODE card 1: \(texts)")
        XCTAssertTrue(texts.contains { $0.contains("S01E02") }, "Name of the next episode: \(texts)")
        XCTAssertTrue(texts.contains { $0.hasPrefix("Nächste Folge in") || $0.hasPrefix("Next episode in") }, "Remaining time: \(texts)")  // language-check: german-data (German interface)
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(focus(app), "next_episode_now", "Focus on Play Now")
        // Press nothing: after 10 s S01E02 starts by itself; at its end the card for S01E03 appears
        XCTAssertTrue(map.waitForNonExistence(timeout: 15), "Card gone after the autostart")
        XCTAssertTrue(map.waitForExistence(timeout: 40), "Card at the end of S01E02")
        let two = Self.texts(map)
        print("NEXT_EPISODE card 2: \(two)")
        XCTAssertTrue(two.contains { $0.contains("S01E03") }, "S01E02 played, now S01E03: \(two)")
        // Cancel: arrow right from "Play Now" to "Cancel", click
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(focus(app), "next_episode_now", "Focus on Play Now")
        // The card is the only focus layer: up and down do not lead out of it (offen.md 0j)
        remote.press(.down)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(focus(app), "next_episode_now", "Arrow down stays on the card")
        remote.press(.up)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(focus(app), "next_episode_now", "Arrow up stays on the card")
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(focus(app), "next_episode_cancel", "Arrow right: Cancel")
        remote.press(.left)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(focus(app), "next_episode_now", "Arrow left: Play Now again")
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        remote.press(.select)
        XCTAssertTrue(map.waitForNonExistence(timeout: 5), "Cancel closes the card")
        let n = try nextEpisode()
        print("NEXT_EPISODE after cancel: \(n)")
        XCTAssertEqual(n["canceled"] as? Bool, true, "Cancel button")
        // Afterwards the bar (end) is shown with focus on a button, arrows move it
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 3), "Bar at the end")
        Thread.sleep(forTimeInterval: 0.6)
        let f1 = focus(app)
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        let f2 = focus(app)
        print("NEXT_EPISODE bar at the end: \(f1) -> \(f2)")
        XCTAssertFalse(f1.isEmpty, "Focus in the bar")
        XCTAssertNotEqual(f1, f2, "Arrow moves the focus in the bar")
        Thread.sleep(forTimeInterval: 11)
        XCTAssertFalse(map.exists, "nothing starts after cancel")
    }

    /// Menu button with the card open: cancels as at Apple, playback stays open
    func testMenuCancels() throws {
        let app = try start("tit-2101")
        let map = element(app, "next_episode")
        XCTAssertTrue(map.waitForExistence(timeout: 40), "Card at the end of S01E01")
        Thread.sleep(forTimeInterval: 1.2)
        remote.press(.menu)
        XCTAssertTrue(map.waitForNonExistence(timeout: 5), "Menu closes the card")
        XCTAssertEqual(try nextEpisode()["canceled"] as? Bool, true, "Menu button cancels")
        XCTAssertTrue(element(app, "play_pause").exists, "Playback stays open")
    }

    func testLastOfSeasonAndSettingOff() throws {
        let app = try start("tit-2103")
        try waitUntilPlaying()
        Thread.sleep(forTimeInterval: 16)
        XCTAssertFalse(element(app, "next_episode").exists, "S01E03 is the last of the season: no card")
        app.terminate()
        let off = try start("tit-2101", ["-app.next_episode", "NO"])
        try waitUntilPlaying()
        Thread.sleep(forTimeInterval: 16)
        XCTAssertFalse(element(off, "next_episode").exists, "Setting off: no card")
    }
}

import XCTest

/// This iPhone or iPad as the remote of another Cinevia app, by touch, against a real app in the tvOS simulator, both in
/// demo mode. `scripts/remote-control-check.sh` starts the Apple TV side and passes on where it is.
@MainActor
final class RemoteControlTests: XCTestCase {
    struct Target {
        /// Where the Apple TV side writes the code while it is on screen
        var codeFile: String
        var api: String
        var token: String
    }

    var target: Target!
    var deviceID = ""

    override func setUp() async throws {
        continueAfterFailure = false
        let e = ProcessInfo.processInfo.environment
        guard let file = e["CINEVIA_REMOTE_CODE"], let api = e["CINEVIA_REMOTE_API"], let token = e["CINEVIA_REMOTE_TOKEN"] else {
            throw XCTSkip("Run with scripts/remote-control-check.sh")
        }
        target = Target(codeFile: file, api: api, token: token)
        deviceID = try await tv("GET", "/health")["device_id"] as? String ?? ""
        XCTAssertFalse(deviceID.isEmpty, "Apple TV side is running")
    }

    override func tearDown() async throws { XCUIDevice.shared.orientation = .portrait }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    @discardableResult
    func tv(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: target.api + "/api/v2" + path)!, timeoutInterval: 20)
        r.httpMethod = method
        r.setValue("Bearer \(target.token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (d, _) = try await URLSession.shared.data(for: r)
        return try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
    }

    func status(_ wanted: String, _ message: String) async throws {
        var s = ""
        for _ in 0..<30 {
            s = try await tv("GET", "/state")["status"] as? String ?? ""
            if s == wanted { return }
            try await Task.sleep(for: .seconds(1.1))
        }
        XCTAssertEqual(s, wanted, message)
    }

    func code() async throws -> String {
        for _ in 0..<40 {
            if let c = try? String(contentsOfFile: target.codeFile, encoding: .utf8), c.count == 6 { return c }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw XCTSkip("No code shown")
    }

    func openSettings(_ app: XCUIApplication) {
        // The question may come by itself for any Apple TV on the network; this test only pairs through the settings
        let no = element(app, "remote:decline")
        if no.waitForExistence(timeout: 6) { no.tap() }
        // On the iPhone the settings are on the first page
        let settings = element(app, "settings")
        if !settings.waitForExistence(timeout: 3) || !settings.isHittable { app.navigationBars.buttons.element(boundBy: 0).tap() }
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Settings button")
        settings.tap()
    }

    func offer(_ app: XCUIApplication) {
        openSettings(app)
        let pair = element(app, "remote:offer:\(deviceID)")
        for _ in 0..<12 where !(pair.exists && pair.isHittable) { app.swipeUp() }
        XCTAssertTrue(pair.waitForExistence(timeout: 10), "Way to pairing in the settings, also after Not now")
        pair.tap()
        XCTAssertTrue(element(app, "remote:pair").waitForExistence(timeout: 5), "Question")
    }

    func testPairControlPutAwayAndPlayThere() async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-without-server", "-setup-hints", "off", "-restore", "off", "-profile-picker", "off", "-remote-forget-all", "1",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let demo = element(app, "demo")
        XCTAssertTrue(demo.waitForExistence(timeout: 30))
        demo.tap()

        // Cancelling takes the code off the other screen
        offer(app)
        shot("1 question")
        element(app, "remote:pair").tap()
        let field = element(app, "remote:code")
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Code field")
        _ = try await code()
        shot("2 code")
        element(app, "remote:cancel").tap()
        for _ in 0..<20 where FileManager.default.fileExists(atPath: target.codeFile) { try await Task.sleep(for: .milliseconds(250)) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.codeFile), "Code gone from the other screen")
        XCTAssertFalse(element(app, "remote:pair").waitForExistence(timeout: 4), "Does not ask again by itself")

        // Wrong code, then the right one, with a name
        offer(app)
        element(app, "remote:pair").tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let right = try await code()
        field.tap()
        field.typeText(right == "000000" ? "111111" : "000000")
        element(app, "remote:confirm").tap()
        XCTAssertTrue(element(app, "remote:message").waitForExistence(timeout: 8), "Wrong code is said")
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + right)
        let name = element(app, "remote:name")
        name.tap()
        name.typeText("Den")
        element(app, "remote:confirm").tap()
        XCTAssertTrue(element(app, "remote:put_away").waitForExistence(timeout: 10), "Remote is open")
        shot("3 nothing playing")

        // Put away: the app is where it was, the bar is there; start a title over there from the detail page
        element(app, "remote:put_away").tap()
        let bar = element(app, "remote:bar")
        XCTAssertTrue(bar.waitForExistence(timeout: 8), "Bar")
        element(app, "library").tap()
        element(app, "range:library").tap()
        let tile = element(app, "title:tit-2001")
        // Fully above the search field, otherwise the tap lands there
        let limit = app.searchFields.firstMatch
        for _ in 0..<8 where !(tile.exists && tile.isHittable && tile.frame.maxY < limit.frame.minY) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(tile.waitForExistence(timeout: 10), "Demo title")
        shot("4 library")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.exists && search.isHittable, "Search stays reachable next to the bar")
        XCTAssertFalse(search.frame.intersects(bar.frame), "Bar does not cover the search")
        tile.tap()
        let there = element(app, "remote:play_there")
        XCTAssertTrue(there.waitForExistence(timeout: 10), "Play on Den")
        shot("5 detail")
        there.tap()
        let toggle = element(app, "remote:toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 20), "Remote shows what is playing")
        try await status("playing", "Plays on the Apple TV")
        shot("6 playing")

        toggle.tap()
        try await status("paused", "Paused by touch")

        // Time line: nothing happens over there until it is confirmed
        try await Task.sleep(for: .seconds(2))
        let before = try await tv("GET", "/state")["position"] as? Double ?? 0
        element(app, "remote:position").adjust(toNormalizedSliderPosition: 0.6)
        let jump = element(app, "remote:jump")
        XCTAssertTrue(jump.waitForExistence(timeout: 5), "Asks before jumping")
        try await Task.sleep(for: .seconds(1.5))
        let still = try await tv("GET", "/state")["position"] as? Double ?? -1
        XCTAssertEqual(still, before, accuracy: 0.5, "Nothing changed yet")
        shot("7 jump")
        jump.tap()
        try await Task.sleep(for: .seconds(2))
        let after = try await tv("GET", "/state")["position"] as? Double ?? 0
        XCTAssertGreaterThan(after, before + 1, "Jumped after confirming")

        // On its side everything stays reachable
        XCUIDevice.shared.orientation = .landscapeLeft
        try await Task.sleep(for: .seconds(1.5))
        shot("8 landscape")
        XCTAssertTrue(element(app, "remote:put_away").isHittable, "Put away reachable on its side")
        XCTAssertTrue(toggle.isHittable && element(app, "remote:what").isHittable, "All buttons reachable on its side without scrolling")
        XCUIDevice.shared.orientation = .portrait
        try await Task.sleep(for: .seconds(1.5))

        // Put away and pick up again: back on the same detail page
        element(app, "remote:put_away").tap()
        XCTAssertTrue(there.waitForExistence(timeout: 5) && there.isHittable, "Same page as before")
        shot("9 put away")
        bar.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))

        // Revoked over there: says so and leads to a new code
        let grants = try await tv("GET", "/access-grants")["access_grants"] as? [[String: Any]] ?? []
        for g in grants where g["role"] as? String == "remote" { try await tv("DELETE", "/access-grants/\(g["id"] as? String ?? "")") }
        let again = element(app, "remote:pair_again")
        XCTAssertTrue(again.waitForExistence(timeout: 10), "Offers to pair again")
        shot("10 revoked")
        again.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10), "New code")
        let new = try await code()
        field.tap()
        field.typeText(new)
        element(app, "remote:confirm").tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "Paired again, still the same film")

        // The Apple TV goes off: says so, and never "nothing is playing, choose a film"
        try Data().write(to: URL(fileURLWithPath: target.codeFile + ".quit"))
        let retry = element(app, "remote:retry")
        XCTAssertTrue(retry.waitForExistence(timeout: 25), "Does not answer")
        shot("11 lost")
        element(app, "remote:put_away").tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5), "No bar for a device that is off")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        openSettings(app)
        let control = element(app, "remote:control:\(deviceID)")
        for _ in 0..<12 where !(control.exists && control.isHittable) { app.swipeUp() }
        control.tap()
        XCTAssertTrue(retry.waitForExistence(timeout: 5), "Opened from the settings it also says that the device is off")
    }
}

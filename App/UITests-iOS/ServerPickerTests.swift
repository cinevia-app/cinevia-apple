import XCTest

/// Server picker (stage A, task Engine 13) with touch against two local servers: the demo server and a locally built
/// server from 0.2.0 (submodule, such as "Lakeside (Test)" on 8798, token with lesen/abspielen). Settings > Choose
/// server: both with a status light, Switch shows the titles of the second (none of the first), Remove asks (Cancel
/// keeps it), Confirm removes it and the library shows the demo server again. Tokens only in memory
/// (`-server2`), nothing changes on the server.
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_SERVER2=http://127.0.0.1:8798 \
///       TEST_RUNNER_CINEVIA_SERVER2_TOKEN=<token> xcodebuild test … -only-testing:Cinevia-iOS-UITests/ServerwahlTests
@MainActor
final class ServerPickerTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_885

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func begins(_ app: XCUIApplication, _ prefix: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
    }

    /// Read the app's control API (GET /view), for screen and elements
    func viewNode() -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/view")!, timeoutInterval: 20)
        r.setValue("Bearer choice", forHTTPHeaderField: "Authorization")
        var data: Data?
        let done = expectation(description: "view")
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 25)
        return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func ids(_ a: [String: Any]) -> [String] { (a["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }

    /// Swipe up until the element is visible and tappable
    func scrollTo(_ app: XCUIApplication, _ e: XCUIElement, max: Int = 10) -> XCUIElement {
        var n = 0
        while !(e.exists && e.isHittable), n < max { app.swipeUp(velocity: .slow); n += 1 }
        return e
    }

    func openServerPicker(_ app: XCUIApplication) {
        // On the iPhone the button sits on the selection: go back until it is tappable (like MetadatenTests)
        let settingsElement = element(app, "settings")
        var n = 0
        while app.navigationBars.buttons.element(boundBy: 0).exists, !settingsElement.isHittable, n < 4 {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 0.8)
            n += 1
        }
        XCTAssertTrue(settingsElement.waitForExistence(timeout: 10), "Settings button")
        settingsElement.tap()
        let buttonNode = scrollTo(app, element(app, "server_choice_open"))
        XCTAssertTrue(buttonNode.waitForExistence(timeout: 10), "Choose server in the settings")
        buttonNode.tap()
        XCTAssertTrue(element(app, "server_add").waitForExistence(timeout: 10), "Server screen")
    }

    func testSwitchAndRemove() throws {
        guard let demo = env["CINEVIA_DEMO"], let other = env["CINEVIA_SERVER2"], let token2 = env["CINEVIA_SERVER2_TOKEN"] else {
            throw XCTSkip("CINEVIA_DEMO, CINEVIA_SERVER2 and CINEVIA_SERVER2_TOKEN missing (two local servers, never the Pi)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-server2", other,
                               "-server2-token", token2, "-setup-hints", "off", "-restore", "off",
                               "-control-port", String(port), "-control-token", "choice"]
        app.launch()
        let tile = NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'")
        XCTAssertTrue(app.descendants(matching: .any).matching(tile).firstMatch.waitForExistence(timeout: 30), "Library of the demo server")
        let before = Set(ids(viewNode()).filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") })

        // Settings > Choose server: both paired servers with a status light
        openServerPicker(app)
        XCTAssertEqual(begins(app, "server_choice:").count, 2, "two paired servers")
        XCTAssertEqual(viewNode()["screen"] as? String, "server_choice")
        let shouldSwitch = begins(app, "server_toggle:").firstMatch
        XCTAssertTrue(shouldSwitch.waitForExistence(timeout: 5), "Switch to the second server")
        let target = String(shouldSwitch.identifier.dropFirst("server_toggle:".count))
        // Status light of the second: probed once (gruen), shown in the control API details
        let green = expectation(for: NSPredicate { _, _ in
            (self.viewNode()["elements"] as? [[String: Any]] ?? []).contains {
                ($0["id"] as? String) == "server_choice:" + target && (($0["details"] as? String) ?? "").contains("green")
            }
        }, evaluatedWith: nil)
        wait(for: [green], timeout: 15)
        shouldSwitch.tap()

        // Library of the second: other titles, none of the demo server
        XCTAssertTrue(app.descendants(matching: .any).matching(tile).firstMatch.waitForExistence(timeout: 30), "Library of the second server")
        Thread.sleep(forTimeInterval: 2)
        let a = viewNode()
        XCTAssertEqual(a["screen"] as? String, "library")
        let after = Set(ids(a).filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") })
        XCTAssertFalse(after.isEmpty, "Titles of the second server")
        XCTAssertTrue(after.isDisjoint(with: before), "no titles of the demo server: \(after.intersection(before))")
        print("SERVERPICKER before \(before.sorted().prefix(4)) after \(after.sorted())")

        // Removing the active one: Cancel keeps it
        openServerPicker(app)
        let removeItem = scrollTo(app, element(app, "server_remove:" + target))
        XCTAssertTrue(removeItem.exists, "Remove the second one")
        removeItem.tap()
        let yes = element(app, "server_remove_confirm")
        XCTAssertTrue(yes.waitForExistence(timeout: 5), "Confirmation")
        // Cancel: the button (identifier) or, if the system shows it as a tap outside, at the top of the screen
        let cancel = element(app, "server_remove_cancel")
        if cancel.exists, cancel.isHittable { cancel.tap() }
        else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap() }
        XCTAssertTrue(yes.waitForNonExistence(timeout: 5))
        XCTAssertEqual(begins(app, "server_choice:").count, 2, "still two after Cancel")

        // Confirm: removed, the library shows the demo server again
        scrollTo(app, element(app, "server_remove:" + target)).tap()
        XCTAssertTrue(yes.waitForExistence(timeout: 5))
        yes.tap()
        let back = expectation(for: NSPredicate { _, _ in
            let a = self.viewNode()
            return a["screen"] as? String == "library"
                && !Set(self.ids(a).filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") }).isDisjoint(with: before)
        }, evaluatedWith: nil)
        wait(for: [back], timeout: 30)
        openServerPicker(app)
        XCTAssertEqual(begins(app, "server_choice:").count, 1, "only the demo server left")
        XCTAssertFalse(element(app, "server_choice:" + target).exists)
    }

    /// POST to the control API (link_oeffnen), answer as JSON
    func link(_ url: String) -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/link")!, timeoutInterval: 30)
        r.httpMethod = "POST"
        r.setValue("Bearer choice", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["url": url])
        var data: Data?
        let done = expectation(description: "link")
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 35)
        return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    /// Stage B: links with server=<server_id> switch; if playback is running, the app asks (Cancel leaves everything,
    /// Switch ends playback and opens the title on the other server); an unknown server is 404.
    func testLinkWithServer() throws {
        guard let demo = env["CINEVIA_DEMO"], let other = env["CINEVIA_SERVER2"], let token2 = env["CINEVIA_SERVER2_TOKEN"] else {
            throw XCTSkip("CINEVIA_DEMO, CINEVIA_SERVER2 and CINEVIA_SERVER2_TOKEN missing (two local servers, never the Pi)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-server2", other,
                               "-server2-token", token2, "-setup-hints", "off", "-restore", "off",
                               "-control-port", String(port), "-control-token", "choice"]
        app.launch()
        let tile = NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'")
        XCTAssertTrue(app.descendants(matching: .any).matching(tile).firstMatch.waitForExistence(timeout: 30), "Library of the demo server")
        // Identifier of the second server from the Server screen view (switch_server:<key>)
        // The app's URL scheme (CINEVIA_URL_SCHEME, product name lowercase; working title)
        let schema = env["CINEVIA_SCHEMA"] ?? "cinevia"
        var secondID = ""
        for _ in 0..<10 where secondID.isEmpty {
            var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/server")!, timeoutInterval: 20)
            r.setValue("Bearer choice", forHTTPHeaderField: "Authorization")
            var data: Data?
            let done = expectation(description: "server")
            URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
            wait(for: [done], timeout: 25)
            let l = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["servers"] as? [[String: Any]]) ?? []
            secondID = l.first { $0["origin"] as? String == "other" }?["server_id"] as? String ?? ""
            if secondID.isEmpty { Thread.sleep(forTimeInterval: 1) }
        }
        XCTAssertFalse(secondID.isEmpty, "server_id of the second server")

        // Detail page on the second server: switches without confirmation
        let a = link("\(schema)://title/tit-1?server=\(secondID)")
        XCTAssertEqual(a["screen"] as? String, "title", "\(a)")

        // Unknown server: 404, nothing happens
        XCTAssertEqual(link("\(schema)://title/tit-1?server=srv-does-not-exist")["status"] as? Int, 404)

        // Playback on the second, then a link to the demo server: confirmation
        _ = link("\(schema)://play/tit-1?server=\(secondID)&position=5")
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "Playback")
        var r = link("\(schema)://title/tit-2001?server=srv-beispiel")
        XCTAssertTrue(ids(r).contains("link_switch"), "Confirmation: \(ids(r))")
        let cancel = element(app, "link_cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), "Confirmation on screen")
        cancel.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(viewNode()["screen"] as? String, "playback", "Cancel: playback continues")
        r = link("\(schema)://title/tit-2001?server=srv-beispiel")
        let shouldSwitch = element(app, "link_switch")
        XCTAssertTrue(shouldSwitch.waitForExistence(timeout: 10))
        shouldSwitch.tap()
        var display = ""
        for _ in 0..<20 where display != "title" {
            Thread.sleep(forTimeInterval: 0.5)
            display = viewNode()["screen"] as? String ?? ""
        }
        XCTAssertEqual(display, "title", "Switch opens the title on the demo server")
    }
}

import XCTest

/// Server picker (stage A, task Engine 13) with the Siri Remote against two local servers: the demo server and a locally
/// built server from 0.2.0 (such as "Lakeside (Test)" on 8798). At the top left of the library "Server" (name of the one shown, before search),
/// in it both servers with a status light; "Switch" shows the titles of the second, none of the first; Menu leads back. Remove
/// is there but not executed here (iOS test). Tokens only in memory (`-server2`), nothing changes on the server.
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_SERVER2=http://127.0.0.1:8798 \
///       TEST_RUNNER_CINEVIA_SERVER2_TOKEN=<token> xcodebuild test … -only-testing:Cinevia-tvOS-UITests/ServerPickerTests
@MainActor
final class ServerPickerTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_904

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
        return own.exists ? own.identifier : "(\(e.label))"
    }

    func viewNode() -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/view")!, timeoutInterval: 20)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var data: Data?
        let done = expectation(description: "view")
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 25)
        return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    func tiles(_ a: [String: Any]) -> Set<String> {
        Set((a["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") })
    }

    /// Press keys until the focus is on `target`; counts the steps (nil = not reached)
    func walk(_ app: XCUIApplication, to target: String, with key: XCUIRemote.Button, atMost: Int = 12) -> Int? {
        for n in 0...atMost {
            if focus(app) == target { return n }
            if n == atMost { break }
            remote.press(key)
            Thread.sleep(forTimeInterval: 0.4)
        }
        return nil
    }

    func testSwitchWithRemote() throws {
        guard let demo = env["CINEVIA_DEMO"], let other = env["CINEVIA_SERVER2"], let token2 = env["CINEVIA_SERVER2_TOKEN"] else {
            throw XCTSkip("CINEVIA_DEMO, CINEVIA_SERVER2 and CINEVIA_SERVER2_TOKEN missing (two local servers, never the Pi)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-server2", other,
                               "-server2-token", token2, "-setup-hints", "off", "-restore", "off",
                               "-control-port", String(port), "-control-token", "t"]
        app.launch()
        let buttonNode = element(app, "server_choice_open")
        XCTAssertTrue(buttonNode.waitForExistence(timeout: 30), "Server at the top of the library")
        Thread.sleep(forTimeInterval: 2)
        let before = tiles(viewNode())
        XCTAssertFalse(before.isEmpty, "Titles of the demo server")
        let nameBefore = buttonNode.label

        // Up into the header row (above Continue Watching and the filter bar)
        var steps = 0
        var f = focus(app)
        var track = [f]
        let header = { (k: String) in k == "server_choice_open" || k == "search" || k == "filter" || (k.hasPrefix("(") && !k.contains(":")) }
        while !header(f), steps < 14 {
            remote.press(.up)
            steps += 1
            Thread.sleep(forTimeInterval: 0.6)
            f = focus(app)
            track.append(f)
        }
        print("SERVERPICKER tvOS up: \(track)")
        // "Server" is to the left of search: go left until the button itself has the focus
        var links = 0
        while !buttonNode.hasFocus, links < 4 {
            remote.press(.left)
            links += 1
            Thread.sleep(forTimeInterval: 0.6)
            track.append(focus(app))
        }
        guard buttonNode.hasFocus else {
            return XCTFail("Focus does not reach Server: \(track)")
        }
        print("SERVERPICKER tvOS: \(steps) up, \(links) left to Server")
        remote.press(.select)
        XCTAssertTrue(element(app, "server_add").waitForExistence(timeout: 10), "Server screen")
        XCTAssertEqual(viewNode()["screen"] as? String, "server_choice")
        let choice = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'server_choice:'"))
        XCTAssertEqual(choice.count, 2, "two paired servers")
        let shouldSwitch = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'server_toggle:'")).firstMatch
        // Servers are told apart by server_id. Example servers all report "srv-example": two of them count as one, both
        // active, and nothing can be switched
        XCTAssertTrue(shouldSwitch.exists, "No switch button: the two servers need different server_id values")
        let target = shouldSwitch.identifier
        guard let downward = walk(app, to: target, with: .down, atMost: 8) else {
            return XCTFail("Focus does not reach Switch, it is on \(focus(app))")
        }
        print("SERVERPICKER tvOS: \(downward) down to \(target)")
        remote.press(.select)

        // Library of the second server, no titles of the first
        let present = expectation(for: NSPredicate { _, _ in
            let a = self.viewNode()
            let k = self.tiles(a)
            return a["screen"] as? String == "library" && !k.isEmpty && k.isDisjoint(with: before)
        }, evaluatedWith: nil)
        wait(for: [present], timeout: 30)
        XCTAssertTrue(buttonNode.waitForExistence(timeout: 10))
        let name = buttonNode.label
        print("SERVERPICKER tvOS after the switch: \(name), \(tiles(viewNode()).sorted())")
        XCTAssertNotEqual(name, nameBefore, "Header row names the new server")
    }
}

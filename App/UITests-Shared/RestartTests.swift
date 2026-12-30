import XCTest

/// Announced restart (task Engine 26, item 3) against `scripts/update-mock.py`: the server announces the
/// restart, above the library it says "Server restarts in n s", then "Server is restarting …", after the return the
/// notice goes away by itself. If playback is running, the server does not install; the page then offers "Install
/// despite running playback …", only after confirmation (iOS: tapped). `scripts/restart-check.py` checks the
/// numbers; this test checks what you see.
///
///     scripts/demo-server.sh --background
///     scripts/update-mock.py --port 8787 --step 1 --restart 5 --announce 6 --wait 3 &
///     TEST_RUNNER_CINEVIA_RESTART=http://127.0.0.1:8787 xcodebuild test … -only-testing:Cinevia-iOS-UITests/RestartTests
@MainActor
final class RestartTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47896
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func mock(_ address: String, _ path: String) async throws {
        var r = URLRequest(url: URL(string: address + path)!, timeoutInterval: 10)
        r.httpMethod = "POST"
        _ = try? await URLSession.shared.data(for: r)
    }

    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 60)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var last = ""
        for _ in 0..<20 {
            do {
                let (d, _) = try await URLSession.shared.data(for: r)
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                last = "\(error)"
                try await Task.sleep(for: .seconds(1))
            }
        }
        XCTFail("Control API unreachable: \(last)")
        return [:]
    }

    func start(_ server: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "start", "-server", server, "-server-token", "demo", "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", token, "-restart-clock", "1",
                               "-connection-interval", "0.25"]
        app.launch()
        return app
    }

    /// First tile of the catalog
    func tile(_ app: XCUIApplication) -> XCUIElement {
        let p = NSPredicate(format: "identifier BEGINSWITH 'tit-' OR identifier BEGINSWITH 'series:' OR identifier BEGINSWITH 'continue_watching:'")
        return app.descendants(matching: .any).matching(p).firstMatch
    }

    /// The page reads server and offer (as on screen) until the version is offered
    func offer() async throws -> String? {
        try await control("GET", "/server")
        for _ in 0..<10 {
            let a = try await control("GET", "/server/update?check_now=true")
            if a["state"] as? String == "available", let v = (a["available"] as? [String: Any])?["version"] as? String { return v }
            try await Task.sleep(for: .seconds(1.5))
        }
        return nil
    }

    func testAnnouncementAboveLibrary() async throws {
        guard let server = env["CINEVIA_RESTART"] else { throw XCTSkip("CINEVIA_RESTART missing (update-mock)") }
        try await mock(server, "/mock/reset")
        let app = start(server)
        XCTAssertTrue(tile(app).waitForExistence(timeout: 30), "Library tiles")
        guard let v = try await offer() else { return XCTFail("no offer from the mock") }
        let r = try await control("POST", "/server/update/install", ["version": v])
        XCTAssertEqual(r["state"] as? String, "running", "\(r)")
        let hint = element(app, "restart_announced")
        XCTAssertTrue(hint.waitForExistence(timeout: 20), "Notice above the library")
        print("RESTART notice: \(hint.label)")
        XCTAssertTrue(tile(app).exists, "Tiles stay")
        // No "Server unreachable" bar during the restart: the notice says why
        try await Task.sleep(for: .seconds(8))
        if hint.exists {
            print("RESTART meanwhile: \(hint.label)")
            XCTAssertFalse(element(app, "connection-bar").exists, "no second bar")
        }
        let fort = NSPredicate(format: "exists == false")
        let e = expectation(for: fort, evaluatedWith: hint)
        await fulfillment(of: [e], timeout: 60)
        XCTAssertTrue(tile(app).exists, "Library after the restart")
        let n = (try await control("GET", "/connection")["restart"] as? [String: Any]) ?? [:]
        XCTAssertEqual(n["again_present"] as? Int, 1, "\(n)")
    }

    #if os(iOS)
    func testDuringPlaybackOnlyAfterConfirmation() async throws {
        guard let server = env["CINEVIA_RESTART"] else { throw XCTSkip("CINEVIA_RESTART missing (update-mock)") }
        try await mock(server, "/mock/reset")
        try await mock(server, "/mock/stream?running=yes")
        let app = start(server)
        XCTAssertTrue(tile(app).waitForExistence(timeout: 30), "Library tiles")
        guard let v = try await offer() else { return XCTFail("no offer from the mock") }
        // First attempt: the server waits for the end of the stream and gives up
        try await control("POST", "/server/update/install", ["version": v])
        var a: [String: Any] = [:]
        for _ in 0..<20 {
            a = try await control("GET", "/server/update")
            if a["state"] as? String == "failed" { break }
            try await Task.sleep(for: .seconds(1.2))
        }
        XCTAssertEqual(a["reason"] as? String, "stream_running", "\(a)")
        // The page offers "anyway", with confirmation
        try await control("POST", "/view", ["screen": "server_state"])
        // The reason is a few rows above the button and leaves the list (lazy) when scrolling on: look for it first
        let reason = element(app, "update_reason"), buttonNode = element(app, "update_despite_stream")
        for _ in 0..<12 where !reason.exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(reason.waitForExistence(timeout: 10), "Reason is shown")
        for _ in 0..<6 where !(buttonNode.exists && buttonNode.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(buttonNode.waitForExistence(timeout: 10), "Install despite running playback button")
        buttonNode.tap()
        let yes = element(app, "update_despite_confirm")
        XCTAssertTrue(yes.waitForExistence(timeout: 5), "Confirmation")
        let before = (try await control("GET", "/server/update")["state"] as? String) ?? "?"
        XCTAssertEqual(before, "failed", "nothing runs without confirmation")
        yes.tap()
        // Now it runs, the restart is announced
        XCTAssertTrue(element(app, "restart_announced").waitForExistence(timeout: 20), "Announcement after despite_stream")
        try await mock(server, "/mock/stream?running=no")
    }
    #endif
}

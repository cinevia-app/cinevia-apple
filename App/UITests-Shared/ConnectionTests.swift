import XCTest

/// Server gone and back (task Engine 12, item 1) against `scripts/connection-mock.py`: port closed, the library
/// stays usable with its tiles, the quiet bar "Server unreachable, trying again" is shown, the detail page comes from
/// the cache; port open, the bar goes away by itself. Cold start without server: tiles and Continue Watching from disk,
/// with bar. With `-connection-distance 0.25` the app probes four times as often (0.5 … 15 s).
///
///     scripts/demo-server.sh --background
///     scripts/connection-mock.py &                     # app 8790, mock control 8791
///     TEST_RUNNER_CINEVIA_CONNECTION=http://127.0.0.1:8790 TEST_RUNNER_CINEVIA_CONNECTION_CONTROL=http://127.0.0.1:8791 \
///       xcodebuild test … -only-testing:Cinevia-iOS-UITests/ConnectionTests
@MainActor
final class ConnectionTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47896
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func mock(_ controlURL: String, _ path: String) async throws {
        var r = URLRequest(url: URL(string: controlURL + path)!, timeoutInterval: 10)
        r.httpMethod = "POST"
        _ = try await URLSession.shared.data(for: r)
    }

    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: String]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 30)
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
                               "-control-port", String(port), "-control-token", token, "-connection-interval", "0.25"]
        app.launch()
        return app
    }

    /// First tile of the catalog (movies tit-…, series serie:…) or of Continue Watching
    func tile(_ app: XCUIApplication) -> XCUIElement {
        let p = NSPredicate(format: "identifier BEGINSWITH 'tit-' OR identifier BEGINSWITH 'series:' OR identifier BEGINSWITH 'continue_watching:'")
        return app.descendants(matching: .any).matching(p).firstMatch
    }

    func connection() async throws -> String { try await control("GET", "/connection")["state"] as? String ?? "?" }

    func testServerGoneAndBack() async throws {
        guard let server = env["CINEVIA_CONNECTION"], let controlURL = env["CINEVIA_CONNECTION_CONTROL"] else {
            throw XCTSkip("CINEVIA_CONNECTION/_CONTROL missing (connection-mock)")
        }
        try await mock(controlURL, "/back")
        let app = start(server)
        XCTAssertTrue(tile(app).waitForExistence(timeout: 30), "Library tiles")
        // Load the detail page once (for the cache), back to the library
        try await control("POST", "/view", ["title_id": "tit-2001"])
        XCTAssertTrue(element(app, "play:dat-2001").waitForExistence(timeout: 15), "Detail page")
        try await control("POST", "/view", ["screen": "library"])
        XCTAssertTrue(tile(app).waitForExistence(timeout: 10))

        // Server gone: the next request fails (here a probe via the control API)
        try await mock(controlURL, "/gone")
        try await control("GET", "/connection?check=true")
        let bar = element(app, "connection-bar")
        XCTAssertTrue(bar.waitForExistence(timeout: 10), "Bar")
        print("CONNECTION bar: \(bar.label)")
        XCTAssertTrue(tile(app).exists, "Tiles stay")
        let z = try await connection()
        XCTAssertTrue(z == "separated" || z == "check", z)
        // Detail page from the cache
        try await control("POST", "/view", ["title_id": "tit-2001"])
        XCTAssertTrue(element(app, "play:dat-2001").waitForExistence(timeout: 10), "Detail page without server")
        XCTAssertFalse(element(app, "error").exists, "no error message")
        try await control("POST", "/view", ["screen": "library"])

        // Back again: the bar goes away by itself (probes at most every 15 s)
        try await mock(controlURL, "/back")
        let method = NSPredicate(format: "exists == false")
        let e = expectation(for: method, evaluatedWith: bar)
        await fulfillment(of: [e], timeout: 25)
        let z2 = try await connection()
        XCTAssertEqual(z2, "connected")
        XCTAssertTrue(tile(app).exists)

        // Cold start without server: tiles and bar
        try await mock(controlURL, "/gone")
        app.terminate()
        let new = start(server)
        XCTAssertTrue(tile(new).waitForExistence(timeout: 30), "Tiles from disk")
        XCTAssertTrue(element(new, "connection-bar").waitForExistence(timeout: 15), "Bar at cold start")
        let w = try await control("GET", "/view")
        let ids = ((w["elements"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
        print("CONNECTION cold start: \(ids.filter { $0.hasPrefix("continue_watching:") }.count) Continue Watching, \(ids.count) elements")
        try await mock(controlURL, "/back")
        let e2 = expectation(for: method, evaluatedWith: element(new, "connection-bar"))
        await fulfillment(of: [e2], timeout: 25)
    }
}

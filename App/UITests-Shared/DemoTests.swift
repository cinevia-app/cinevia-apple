import XCTest

/// Demo mode (App Review, guideline 2.1; DemoMode.swift): first launch without a server, "View Demo", library with
/// the built-in catalog, series, detail page, playing the built-in clip, settings. Needs no server and no network.
/// Navigation goes through the app's control API (like StoreScreenshotsTests), so the path is the same on tvOS, iOS and
/// macOS; it additionally checks that the button is on screen.
///
///     xcodebuild test -scheme Cinevia-tvOS -destination 'platform=tvOS Simulator,name=Apple TV 4K (3rd generation)' \
///       -only-testing:Cinevia-tvOS-UITests/DemoTests
@MainActor
final class DemoTests: XCTestCase {
    let port = 47883
    let token = "demo_test"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testDemoWithoutServer() async throws {
        let app = XCUIApplication()
        app.launchArguments = ["-without-server", "-setup-hints", "off", "-restore", "off",
                               "-control-port", String(port), "-control-token", token]
        app.launch()
        XCTAssertTrue(element(app, "demo").waitForExistence(timeout: 30), "View Demo button at first launch")

        let library = try await control(["activate": "demo"])
        XCTAssertEqual(library["screen"] as? String, "library", "Demo opens the library")
        XCTAssertEqual(library["title"] as? String, "Demo")
        let ids = (library["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        XCTAssertTrue(ids.contains("title:tit-2001"), "Movie from the demo catalog: \(ids.prefix(40))")
        XCTAssertTrue(ids.contains("series:ser-n-hafenamt-lindholm"), "Series from the demo catalog")
        XCTAssertTrue(element(app, "title:tit-2001").waitForExistence(timeout: 15), "Tile on screen")

        // Series with episodes
        let series = try await control(["activate": "series:ser-n-hafenamt-lindholm"])
        let episodes = (series["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.filter { $0.hasPrefix("episode:") }
        XCTAssertFalse(episodes.isEmpty, "Episodes of the demo series")
        print("DEMO episodes: \(episodes)")

        // Movie: detail page with version, playing the built-in clip
        _ = try await control(["screen": "library"])
        let detail = try await control(["activate": "title:tit-2001"])
        let buttonList = (detail["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        XCTAssertTrue(buttonList.contains("play:dat-2001"), "Play on the detail page: \(buttonList)")
        _ = try await control(["activate": "play:dat-2001"])
        var position = 0.0
        for _ in 0..<20 where position < 1 {
            try await Task.sleep(for: .seconds(0.5))
            position = (try await readInto("/state"))["position"] as? Double ?? 0
        }
        XCTAssertGreaterThan(position, 1, "Clip is playing")
        print("DEMO playback at \(position) s")

        // Settings reachable
        let settings = try await control(["screen": "settings"])
        XCTAssertEqual(settings["screen"] as? String, "settings")

        // End demo: back to the server screen, demo offered again
        let end = try await control(["activate": "demo_quit"])
        XCTAssertEqual(end["screen"] as? String, "server", "After ending the demo: find server")
        XCTAssertTrue(element(app, "demo").waitForExistence(timeout: 15), "Demo offered again")
    }

    @discardableResult
    func control(_ request: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/view")!, timeoutInterval: 40)
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: request)
        let (data, response) = try await URLSession.shared.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        XCTAssertEqual(status, 200, "\(request): \(String(decoding: data, as: UTF8.self).prefix(300))")
        try await Task.sleep(for: .seconds(1))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    func readInto(_ path: String) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2" + path)!, timeoutInterval: 20)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: r)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
}

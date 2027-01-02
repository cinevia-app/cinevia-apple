import XCTest

/// Screenshots for the store pages (scripts/screenshots.sh): start, library, movie with version and audio, series,
/// settings.
/// The same on tvOS, iOS (iPhone, iPad) and macOS. Navigation goes through the app's control API
/// (`POST /api/v2/view` with `activate`, like navigate), not through taps, remote or
/// keyboard: that way the path is the same on all platforms and does not depend on the language.
/// Each screenshot is attached to the result as "storebild-<nr>-<name>"; the script fetches it with xcresulttool.
///
/// Runs only with TEST_RUNNER_CINEVIA_STORE_SCREENSHOTS=1 (and a server like the other UI tests), otherwise skipped.
@MainActor
final class StoreScreenshotsTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47881
    let token = "store_screenshots"

    override func setUp() async throws {
        continueAfterFailure = true
    }

    func testStoreImages() async throws {
        guard env["CINEVIA_STORE_SCREENSHOTS"] == "1" else { throw XCTSkip("CINEVIA_STORE_SCREENSHOTS not set") }
        guard let server = env["CINEVIA_SERVER"], let serverToken = env["CINEVIA_TOKEN"] else {
            throw XCTSkip("CINEVIA_SERVER or CINEVIA_TOKEN missing")
        }
        let series = env["CINEVIA_STORE_SCREENSHOT_SERIES"] ?? "ser-n-hafenamt-lindholm"
        let episode = env["CINEVIA_STORE_SCREENSHOT_EPISODE"] ?? "tit-2102"
        let movie = env["CINEVIA_STORE_SCREENSHOT_FILM"] ?? "tit-2004"

        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "start", "-setup-hints", "off", "-remote-control-badge", "off", "-server", server, "-server-token", serverToken,
                               "-control-port", String(port), "-control-token", token]
            + (env["CINEVIA_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'start_'")).firstMatch
            .waitForExistence(timeout: 40), "Start page")
        try await waitForPoster()
        image("01-start")

        try await activate("range:library")
        let tile = app.descendants(matching: .any).matching(identifier: "series:\(series)").firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 40), "Library")
        try await waitForPoster()
        image("02-library")

        try await activate("title:\(movie)")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'version:'")).firstMatch
            .waitForExistence(timeout: 15), "Movie detail with version")
        try await Task.sleep(for: .seconds(3))
        image("03-film")

        try await control(["screen": "library"])
        try await activate("range:library")
        try await activate("series:\(series)")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "episode:\(episode)").firstMatch.waitForExistence(timeout: 15), "Series")
        try await Task.sleep(for: .seconds(2))
        image("04-series")

        // Settings via the control API's screen switch (like navigate with screen)
        try await control(["screen": "settings"])
        try await Task.sleep(for: .seconds(2))
        image("05-settings")
    }

    /// Wait briefly until the visible posters are loaded (they come from the server one by one)
    func waitForPoster() async throws {
        try await Task.sleep(for: .seconds(6))
    }

    func image(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "storebild-\(name)"
        a.lifetime = .keepAlways
        add(a)
    }

    /// Activate an element via the app's control API (like a click); control API errors fail the test
    func activate(_ id: String) async throws {
        try await control(["activate": id])
    }

    func control(_ request: [String: String]) async throws {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/view")!)
        r.httpMethod = "POST"
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: request)
        let (data, response) = try await URLSession.shared.data(for: r)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        XCTAssertEqual(status, 200, "\(request): \(String(decoding: data, as: UTF8.self).prefix(300))")
        try await Task.sleep(for: .seconds(1.5))
    }
}

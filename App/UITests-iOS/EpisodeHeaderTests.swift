import XCTest

/// Long episode title on the iPhone (task Engine 31, item 3): the detail page of an episode shows the episode title as
/// heading in the bar and "Series · S01E02" below it, instead of "Hafenamt Lindholm S01E02 (2022)" truncated without the
/// episode title. The same in the header of the player's control bar and in `get_view` (`title`, element
/// `kopf_unterzeile`). A movie keeps one line. Against the demo server (Hafenamt Lindholm S01E02 "Ebbe").
/// Texts come from `get_view`, so this also works with `-testLanguage en` (English episode title from the metadata).
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS \
///       -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/EpisodeHeaderTests
@MainActor
final class EpisodeHeaderTests: XCTestCase {
    let port = 47_911
    let token = "t"
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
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

    func start() throws -> XCUIApplication {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", token]
        app.launch()
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 40), "Library with tiles")
        return app
    }

    static func subLine(_ a: [String: Any]) -> String? {
        ((a["elements"] as? [[String: Any]]) ?? []).first { $0["id"] as? String == "header_subtitle_line" }?["text"] as? String
    }

    /// A navigation bar text with exactly this content (iPad: sidebar and detail have one bar each)
    func inHeader(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.navigationBars.staticTexts.matching(NSPredicate(format: "label == %@", text)).firstMatch
    }

    func testEpisodeTitleInHeader() async throws {
        let app = try start()
        let window = app.windows.firstMatch.frame
        try await control("POST", "/view", ["title_id": "tit-2102"])
        XCTAssertTrue(element(app, "meta:episode").waitForExistence(timeout: 20), "Episode detail page")
        let a = try await control("GET", "/view")
        let title = try XCTUnwrap(a["title"] as? String, "title in view_read")
        let under = try XCTUnwrap(Self.subLine(a), "kopf_unterzeile in view_read: \(a["elements"] ?? "")")
        print("EPISODEHEADER detail page: title=\(title) unterzeile=\(under) window=\(window.width)x\(window.height)")
        XCTAssertFalse(title.contains("S01E02"), "Heading is the episode title, not \(title)")
        XCTAssertFalse(title.contains("Hafenamt"), "Heading without series name: \(title)")
        XCTAssertEqual(under, "Hafenamt Lindholm · S01E02", "Subtitle line")

        let t = inHeader(app, title)
        let u = inHeader(app, under)
        XCTAssertTrue(t.waitForExistence(timeout: 5), "Episode title in the navigation bar")
        XCTAssertTrue(u.exists, "Series and episode in the navigation bar")
        print("EPISODEHEADER bar: title \(t.frame) unterzeile \(u.frame)")
        for (name, e) in [("Episode title", t), ("Subtitle line", u)] {
            XCTAssertGreaterThanOrEqual(e.frame.minX, window.minX, "\(name) left within the window")
            XCTAssertLessThanOrEqual(e.frame.maxX, window.maxX, "\(name) right within the window")
            XCTAssertGreaterThan(e.frame.width, 0, "\(name) visible")
        }
        XCTAssertLessThan(t.frame.minY, u.frame.minY, "Subtitle line below the episode title")

        // A movie: one line as before, no subtitle line
        try await control("POST", "/view", ["title_id": "tit-2001"])
        XCTAssertTrue(element(app, "meta:header").waitForExistence(timeout: 20), "Movie detail page")
        try await Task.sleep(for: .seconds(1))
        let movie = try await control("GET", "/view")
        print("EPISODEHEADER movie: title=\(movie["title"] ?? "")")
        XCTAssertNil(Self.subLine(movie), "Movie without subtitle line")
        XCTAssertTrue((movie["title"] as? String)?.isEmpty == false, "Movie with title")
    }

    func testEpisodeTitleInPlayer() async throws {
        let app = try start()
        try await control("POST", "/playback", ["title_id": "tit-2102"])
        try await control("POST", "/view", ["reveal": "controls"])
        let header = element(app, "playback_title")
        XCTAssertTrue(header.waitForExistence(timeout: 30), "Control bar header")
        // The app fetches the title from the server after the start
        var a: [String: Any] = [:]
        for _ in 0..<20 {
            a = try await control("GET", "/view")
            if Self.subLine(a) != nil { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let title = try XCTUnwrap(a["title"] as? String, "title of playback")
        let under = try XCTUnwrap(Self.subLine(a), "kopf_unterzeile of playback")
        try await control("POST", "/view", ["reveal": "controls"])
        print("EPISODEHEADER player: title=\(title) unterzeile=\(under) label=\(header.label)")
        XCTAssertEqual(under, "Hafenamt Lindholm · S01E02", "Subtitle line in the player")
        XCTAssertFalse(title.contains("S01E02"), "Episode title in the player: \(title)")
        XCTAssertTrue(header.label.contains(title), "VoiceOver reads the episode title: \(header.label)")
        XCTAssertTrue(header.label.contains(under), "VoiceOver reads series and episode: \(header.label)")
    }
}

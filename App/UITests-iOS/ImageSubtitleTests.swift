import XCTest

/// Image subtitles from the server (`format=images`) with touch: selected in the track list like text tracks, the image
/// lies over the video. Against the mock in front of the demo server (scripts/image-sources-mock.py: track 3 VobSub,
/// track 4 PGS forced, PNG per number, delays every image by 150 ms); numbers via the control API (diagnose) and the mock.
///
///     scripts/demo-server.sh --background
///     scripts/image-sources-mock.py --delay 150 &
///     TEST_RUNNER_CINEVIA_FRAMES=http://127.0.0.1:8792 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS \
///       -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/ImageSubtitleTests
@MainActor
final class ImageSubtitleTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_894

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func request(_ url: URL, method: String = "GET", body: [String: Any]? = nil, token: String? = "t") throws -> [String: Any] {
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = method
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var data: Data?
        let done = expectation(description: url.path)
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 20)
        return try XCTUnwrap(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, url.path)
    }

    func control(_ path: String, _ body: [String: Any]? = nil) throws -> [String: Any] {
        try request(URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, method: body == nil ? "GET" : "POST", body: body)
    }

    func testSelectServerImageSubtitles() throws {
        guard let mock = env["CINEVIA_FRAMES"] else { throw XCTSkip("CINEVIA_FRAMES missing (image-sources-mock.py)") }
        _ = try request(URL(string: mock + "/mock/reset")!, method: "POST", body: [:], token: nil)
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", mock, "-server-token", "demo", "-control-port", String(port), "-control-token", "t",
                               "-setup-hints", "off", "-diagnose"]
        app.launch()
        // Until the library is up (the control API only answers after the start)
        var display = ""
        for _ in 0..<60 where display != "library" {
            Thread.sleep(forTimeInterval: 0.5)
            display = (try? control("/view"))?["screen"] as? String ?? ""
        }
        XCTAssertEqual(display, "library")
        _ = try control("/playback", ["title_id": "tit-2102"])
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "Playback")

        // Before the choice the app loads neither schedule nor images (easy on the Pi)
        Thread.sleep(forTimeInterval: 1.5)
        var snapshot = try request(URL(string: mock + "/mock/status")!, token: nil)
        XCTAssertEqual(snapshot["schedules"] as? Int, 0, "\(snapshot)")
        XCTAssertEqual(snapshot["images"] as? Int, 0, "\(snapshot)")

        // Track list: both server tracks, selectable like text tracks
        // Show the track list via the control API (a tap on "tracks" hits the touch area underneath in the simulator,
        // SpulGestenTests); the choice is then made with the finger
        _ = try control("/commands", ["command": "pause"])
        _ = try control("/view", ["activate": "tracks"])
        let track = element(app, "track:10003")
        _ = track.waitForExistence(timeout: 10)
        XCTAssertTrue(track.exists, "Server track VobSub in the list")
        XCTAssertTrue(element(app, "track:10004").exists, "Server track PGS in the list")
        XCTAssertTrue(track.isEnabled)
        track.tap()
        var selected = false
        for _ in 0..<10 where !selected {
            Thread.sleep(forTimeInterval: 0.3)
            let list = try control("/tracks")["tracks"] as? [[String: Any]] ?? []
            selected = list.contains { $0["number"] as? Int == 10003 && $0["selected"] as? Bool == true }
        }
        XCTAssertTrue(selected, "selected (tracks_list), element: \(track.isSelected)")

        // To the start so images become due; then the engine's numbers
        _ = try control("/commands", ["command": "jump", "position": 0.5])
        _ = try control("/commands", ["command": "next"])
        var d: [String: Any] = [:]
        for _ in 0..<20 {
            Thread.sleep(forTimeInterval: 0.5)
            d = try control("/diagnostics")
            if d["subtitleImage"] != nil { break }
        }
        XCTAssertEqual(d["subtitleSource"] as? String, "Server images", "\(d["subtitleSource"] ?? "-")")
        XCTAssertNotNil(d["subtitleImage"], "Image over the video")
        let s = try XCTUnwrap(d["serverSubtitles"] as? [String: Any])
        XCTAssertEqual(s["schedule"] as? String, "ready")
        XCTAssertLessThanOrEqual(s["atMostInFlight"] as? Int ?? 9, 2)
        snapshot = try request(URL(string: mock + "/mock/status")!, token: nil)
        XCTAssertEqual(snapshot["schedules"] as? Int, 1, "\(snapshot)")
        XCTAssertLessThanOrEqual(snapshot["at_most_concurrent"] as? Int ?? 9, 2, "\(snapshot)")

        // Off again: no image
        _ = try control("/subtitles", ["off": true])
        Thread.sleep(forTimeInterval: 0.5)
        d = try control("/diagnostics")
        XCTAssertNil(d["subtitleImage"])
    }

    /// Server 0.3.0 reads image tracks from disc images the first time: `503 subtitle_being_read` with `percent` and
    /// `Retry-After`. The track stays selected, playback shows the progress, the app asks again after Retry-After
    /// (not more often) and then shows the images.
    func testServerImageSubtitlesBeingRead() throws {
        guard let mock = env["CINEVIA_FRAMES"] else { throw XCTSkip("CINEVIA_FRAMES missing (image-sources-mock.py)") }
        _ = try request(URL(string: mock + "/mock/reset")!, method: "POST", body: ["being_read": 2], token: nil)
        defer { _ = try? request(URL(string: mock + "/mock/reset")!, method: "POST", body: [:], token: nil) }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", mock, "-server-token", "demo", "-control-port", String(port), "-control-token", "t",
                               "-setup-hints", "off", "-diagnose"]
        app.launch()
        var display = ""
        for _ in 0..<60 where display != "library" {
            Thread.sleep(forTimeInterval: 0.5)
            display = (try? control("/view"))?["screen"] as? String ?? ""
        }
        _ = try control("/playback", ["title_id": "tit-2102", "position": 0.5])
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "Playback")
        _ = try control("/subtitles", ["track": 10003])
        // First answer 503 (0 %): notice over the picture, track stays selected
        XCTAssertTrue(element(app, "subtitle_being_read").waitForExistence(timeout: 5), "Being read notice")
        var d = try control("/diagnostics")
        let s = try XCTUnwrap(d["serverSubtitles"] as? [String: Any])
        XCTAssertTrue((s["schedule"] as? String ?? "").hasPrefix("being read"), "\(s)")
        let list = try control("/tracks")["tracks"] as? [[String: Any]] ?? []
        XCTAssertTrue(list.contains { $0["number"] as? Int == 10003 && $0["selected"] as? Bool == true }, "Track stays selected")
        // Ready after Retry-After twice (2 s), image there, notice gone; exactly three schedule fetches
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 0.5)
            d = try control("/diagnostics")
            if d["subtitleImage"] != nil { break }
        }
        XCTAssertEqual((d["serverSubtitles"] as? [String: Any])?["schedule"] as? String, "ready")
        XCTAssertEqual((d["serverSubtitles"] as? [String: Any])?["beingReadRequests"] as? Int, 2)
        XCTAssertNotNil(d["subtitleImage"], "Image over the video")
        XCTAssertFalse(element(app, "subtitle_being_read").exists, "Notice gone")
        let snapshot = try request(URL(string: mock + "/mock/status")!, token: nil)
        XCTAssertEqual(snapshot["schedules"] as? Int, 3, "\(snapshot)")
    }

}

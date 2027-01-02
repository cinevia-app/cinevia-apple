import XCTest

/// Angle selection during playback (iPhone, iPad): the track list shows the "Angle" section only with more than one
/// angle, playback starts with angle 1, a tap on "Angle 2" switches at the same position. Medium: the angle Blu-ray of
/// the test media from the server repo (check/test-media/bdmv-angles, H.264, two angles), over HTTP:
///
///     scripts/range-server.py TestData/angle 8651 &
///     TEST_RUNNER_CINEVIA_ANGLE_MEDIA=http://127.0.0.1:8651/bdmv-angles/ xcodebuild test -project Cinevia.xcodeproj \
///       -scheme Cinevia-iOS -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/AngleUITests
///
/// Cross-check without angles: CINEVIA_SEEK_MEDIA (a single file) shows no "Angle" section.
@MainActor
final class AngleUITests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_896

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func readInto(_ path: String, _ body: [String: Any]? = nil) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var data: Data?
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 15)
        return try XCTUnwrap(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, path)
    }

    func start(_ medium: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-open", medium, "-control-port", String(port), "-control-token", "t", "-setup-hints", "off"]
        app.launch()
        return app
    }

    /// Show the track list via the control API (a tap on "tracks" hits the touch area underneath in the simulator, as in
    /// ImageSubtitleTests); the choice is then made with the finger
    func openTracks(_ app: XCUIApplication) throws {
        _ = try readInto("/view", ["activate": "tracks"])
    }

    func testSelectAngle() throws {
        guard let medium = env["CINEVIA_ANGLE_MEDIA"] else { throw XCTSkip("CINEVIA_ANGLE_MEDIA missing (bdmv-angles via range-server)") }
        let app = start(medium)
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "Playback")
        var d = try readInto("/diagnostics")
        XCTAssertEqual(d["angleCount"] as? Int, 2, "two angles")
        XCTAssertEqual(d["angle"] as? Int, 1, "Starts with angle 1")
        // The film lasts ten seconds: on a slow machine it would be over before the angle is chosen
        XCTAssertNotNil(try readInto("/commands", ["command": "pause"])["state"], "Paused")

        try openTracks(app)
        let w1 = element(app, "angle:1"), w2 = element(app, "angle:2")
        if !w1.waitForExistence(timeout: 10) {
            let ids = app.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier).filter { !$0.isEmpty }
            print("ANGLE elements: \(ids)")
        }
        XCTAssertTrue(w1.exists, "Angle 1 in the list")
        XCTAssertTrue(w2.exists, "Angle 2 in the list")
        XCTAssertTrue(w1.isSelected, "Angle 1 selected")
        XCTAssertFalse(element(app, "angle:3").exists, "no angle 3")
        // A refused command answers with a problem, without a state
        XCTAssertNotNil(try readInto("/commands", ["command": "next"])["state"], "Goes on before the switch")
        w2.tap()

        var selected = false
        for _ in 0..<20 where !selected {
            Thread.sleep(forTimeInterval: 0.5)
            d = try readInto("/diagnostics")
            selected = d["angle"] as? Int == 2
        }
        print("ANGLE after tap: angle \(d["angle"] ?? "-") of \(d["angleCount"] ?? "-"), error \(d["angleError"] ?? "-")")
        XCTAssertTrue(selected, "Angle 2 selected")
        XCTAssertTrue(element(app, "angle:2").waitForExistence(timeout: 5), "List still shows the angles")
        XCTAssertTrue(element(app, "angle:2").isSelected, "Angle 2 marked")
        // Playback continues
        let p0 = try XCTUnwrap(readInto("/state")["position"] as? Double)
        Thread.sleep(forTimeInterval: 2.2)
        let p1 = try XCTUnwrap(readInto("/state")["position"] as? Double)
        XCTAssertGreaterThan(p1, p0, "Time advances after the switch")
    }

    func testNoAnglesNoSection() throws {
        guard let medium = env["CINEVIA_SEEK_MEDIA"] else { throw XCTSkip("CINEVIA_SEEK_MEDIA missing (build/seek/long.mkv)") }
        let app = start(medium)
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "Playback")
        try openTracks(app)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(element(app, "angle:1").exists, "no Angle section with a single angle")
        XCTAssertEqual(try readInto("/diagnostics")["angleCount"] as? Int, 1)
    }
}

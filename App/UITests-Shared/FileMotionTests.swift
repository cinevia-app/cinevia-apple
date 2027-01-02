import XCTest

/// File in motion (task Engine 26, item 2) against `scripts/connection-mock.py` with a long file: during playback
/// the stream answers `503 file_moving`; over the picture it says "File is being moved", no error, afterwards
/// playback continues at that position. If `404` follows, playback closes and the library says that the file is no
/// longer there. `scripts/motion-check.py` checks the numbers; this test checks what you see.
///
///     scripts/demo-server.sh --background
///     scripts/connection-mock.py --long-file TestData/long_h264_aac.mkv --throttle 16000 &
///     TEST_RUNNER_CINEVIA_CONNECTION=http://127.0.0.1:8790 TEST_RUNNER_CINEVIA_CONNECTION_CONTROL=http://127.0.0.1:8791 \
///       xcodebuild test … -only-testing:Cinevia-iOS-UITests/FileMotionTests
@MainActor
final class FileMotionTests: XCTestCase {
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

    /// Waits until playback is running and at least at `fromPoint`
    func playing(fromPoint: Double, seconds: Int = 30) async throws -> [String: Any] {
        var z: [String: Any] = [:]
        for _ in 0..<seconds {
            z = try await control("GET", "/state")
            if z["status"] as? String == "playing", (z["position"] as? Double ?? 0) >= fromPoint - 1 { return z }
            try await Task.sleep(for: .seconds(1.1))
        }
        return z
    }

    func testFileIsMovedAndThenGone() async throws {
        guard let server = env["CINEVIA_CONNECTION"], let controlURL = env["CINEVIA_CONNECTION_CONTROL"] else {
            throw XCTSkip("CINEVIA_CONNECTION/_CONTROL missing (connection-mock)")
        }
        try await mock(controlURL, "/back")
        try await mock(controlURL, "/move/end")
        // Playback reports progress for tit-2001; the demo server has none there, and other tests expect the
        // Continue Watching row as in the catalog: delete it again at the end (even if the test fails)
        addTeardownBlock { [server] in
            try? await Task.sleep(for: .seconds(2))
            var r = URLRequest(url: URL(string: server + "/api/v2/progress/tit-2001")!, timeoutInterval: 10)
            r.httpMethod = "DELETE"
            r.setValue("Bearer demo", forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: r)
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", "demo", "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", token]
        app.launch()
        try await control("POST", "/playback", ["title_id": "tit-2001", "position": 30])
        let z = try await playing(fromPoint: 30)
        XCTAssertEqual(z["status"] as? String, "playing", "\(z)")
        guard (z["duration"] as? Double ?? 0) > 200 else {
            try await control("POST", "/commands", ["command": "stop"])
            throw XCTSkip("Mock without --long-file (duration \(z["duration"] ?? "?") s)")
        }

        // In motion: a jump to a new position needs a new range, the stream answers 503
        try await mock(controlURL, "/move?file=dat-2001&seconds=8&then=continue")
        try await control("POST", "/commands", ["command": "jump", "position": 150])
        let hint = element(app, "file_moving")
        XCTAssertTrue(hint.waitForExistence(timeout: 8), "Notice over the picture")
        print("MOTION notice: \(hint.label)")
        XCTAssertFalse(element(app, "error").exists, "no error")
        let fort = NSPredicate(format: "exists == false")
        let e = expectation(for: fort, evaluatedWith: hint)
        await fulfillment(of: [e], timeout: 20)
        let z2 = try await playing(fromPoint: 150)
        XCTAssertEqual(z2["status"] as? String, "playing", "\(z2)")
        XCTAssertEqual(z2["file_id"] as? String, "dat-2001")

        // Gone for good: 404 after the move, back to the library with a message
        // 12 s: querying the UI itself takes a few seconds during playback
        try await mock(controlURL, "/move?file=dat-2001&seconds=12&then=gone")
        // to a position not read yet (the engine still has blocks around 60 s from the start in memory)
        try await control("POST", "/commands", ["command": "jump", "position": 215])
        XCTAssertTrue(hint.waitForExistence(timeout: 10), "Notice before the 404")
        let message = element(app, "file_path")
        XCTAssertTrue(message.waitForExistence(timeout: 30), "Message in the library")
        print("MOTION message: \(message.label)")
        let z3 = try await control("GET", "/state")
        XCTAssertEqual(z3["status"] as? String, "empty", "\(z3)")
        try await mock(controlURL, "/move/end")
        app.terminate()
    }
}

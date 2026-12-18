import XCTest

/// Library fluidity: scrolls once through a synthetic catalog (about 660 tiles) with the Siri Remote and writes the
/// app's measurement (diagnose, "ui": missed frames per second, longest stutter, stutter time) as
/// FLUIDITY lines and, if FLUIDITY_FILE is set, as JSON into that file.
///
///     DEMO_SYNTHETIC=1600 DEMO_PORT=8797 scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_SYNTHETIC=http://127.0.0.1:8797 TEST_RUNNER_FLUIDITY_FILE=$PWD/build/fluessigkeit.json \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/FluessigkeitTests
@MainActor
final class FluidityTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_893

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// Focus from the control API (`diagnose`, UI focus, the app's focus engine). An XCUI query over the
    /// whole tree runs into the snapshot time limit with 10,000 titles, `get_view` returns 1 MB of elements from
    /// the main thread (catalog load, task Engine 25 item 3).
    func focus(_ app: XCUIApplication) -> String {
        if let f = (try? ui())?["focus"] as? String, !f.isEmpty { return f }
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    /// diagnose via the app's control API (runs in the simulator on the Mac, so 127.0.0.1)
    func ui() throws -> [String: Any] {
        try XCTUnwrap(control("diagnostics")["ui"] as? [String: Any], "ui in diagnose")
    }

    /// GET /api/v2/<path> of the control API
    func control(_ path: String) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/\(path)")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var data: Data?
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 15)
        return try XCTUnwrap(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, path)
    }

    func testScrollThrough600Tiles() throws {
        guard let server = env["CINEVIA_SYNTHETIC"] else { throw XCTSkip("CINEVIA_SYNTHETIC missing (DEMO_SYNTHETIC=1600 scripts/demo-server.sh)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", "t"]
        app.launch()
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 60), "Library")
        Thread.sleep(forTimeInterval: 3)
        let start = focus(app)
        print("FLUIDITY start: \(start)")
        // Down to the end: row by row, as fast as a person presses (about 4 per second); every 25 presses
        // check whether the focus still moves
        var pressButton = 0, before = start
        let beginning = Date()
        while pressButton < 400 {
            for _ in 0..<25 {
                remote.press(.down)
                Thread.sleep(forTimeInterval: 0.25)
            }
            pressButton += 25
            let f = focus(app)
            print("FLUIDITY after \(pressButton): \(f)")
            if f == before { break }
            before = f
        }
        let duration = Date().timeIntervalSince(beginning)
        Thread.sleep(forTimeInterval: 1.5)
        let o = try ui()
        let g = try XCTUnwrap(o["total"] as? [String: Any])
        print("FLUIDITY \(pressButton) presses in \(Int(duration)) s, end at \(before)")
        print("FLUIDITY total: \(g)")
        print("FLUIDITY rollvorgaenge: \(o["scrolls"] ?? "-"), takt_hz: \(o["clock_hz"] ?? "-")")
        if let file = env["FLUIDITY_FILE"] {
            var off = o
            off["press"] = pressButton
            off["duration_s"] = (duration * 10).rounded() / 10
            off["end"] = before
            off["device"] = "tvOS-Simulator"
            let d = try JSONSerialization.data(withJSONObject: off, options: [.prettyPrinted, .sortedKeys])
            try d.write(to: URL(fileURLWithPath: file))
        }
        XCTAssertGreaterThan((g["seconds"] as? Double) ?? 0, 5, "scrolled and measured")
        XCTAssertGreaterThan((g["ticks"] as? Int) ?? 0, 100, "frames counted")
    }
}

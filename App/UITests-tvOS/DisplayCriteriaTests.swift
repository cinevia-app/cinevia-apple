import XCTest

/// Display criteria (match content): set exactly once at playback start, held until the end, untouched by UI changes
/// (bar, track list, scrubbing, pause, settings on top); only the end of playback releases them (2 s delayed). With HUD
/// and a simulated mode switch (simulated display mode switch: start/end notifications as on the device), so that HUD
/// and diagnostics survive the switch (crash with -hud on the device).
///
///     TEST_RUNNER_CINEVIA_SEEK_MEDIA=$PWD/build/seek/long.mkv xcodebuild test … -only-testing:Cinevia-tvOS-UITests/DisplayCriteriaTests
@MainActor
final class DisplayCriteriaTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_902

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func display() throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/diagnostics")!, timeoutInterval: 10)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        var data: Data?
        let done = expectation(description: "diagnose")
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 15)
        let d = try XCTUnwrap(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        return try XCTUnwrap(d["display"] as? [String: Any])
    }

    func number(_ a: [String: Any], _ k: String) -> Int { a[k] as? Int ?? -1 }

    func testSetOnceAndKeep() throws {
        guard let medium = env["CINEVIA_SEEK_MEDIA"] else { throw XCTSkip("CINEVIA_SEEK_MEDIA missing (build/seek/long.mkv)") }
        let app = XCUIApplication()
        app.launchArguments = ["-open", medium, "-hud", "-display-switch-replay", "-control-port", String(port),
                               "-control-token", "t", "-setup-hints", "off"]
        app.launch()
        XCTAssertTrue(element(app, "back").waitForExistence(timeout: 30), "Playback")
        XCTAssertTrue(element(app, "diagnose").waitForExistence(timeout: 5), "HUD on")
        // During the mode switch (2.9 s) HUD and diagnostics keep running
        Thread.sleep(forTimeInterval: 1)
        let during = try display()
        print("DISPLAY during: running \(during["switch_running"] ?? "-"), stale \(during["screen_stale"] ?? "-")")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(app.state, .runningForeground, "App keeps running after the mode switch with HUD")

        // UI: bar on/off, track list, scrubbing, pause, resume, settings and back
        for _ in 0..<2 {
            remote.press(.select); Thread.sleep(forTimeInterval: 1)
            remote.press(.right); Thread.sleep(forTimeInterval: 0.6)
            remote.press(.playPause); Thread.sleep(forTimeInterval: 1)
            remote.press(.playPause); Thread.sleep(forTimeInterval: 1)
        }
        Thread.sleep(forTimeInterval: 6) // bar fades out
        let a = try display()
        print("DISPLAY after interaction: set \(number(a, "criteria_set_count")), cleared \(number(a, "criteria_deleted_count")), "
              + "calls \(number(a, "criteria_preference_calls")), mode switches \(number(a, "switches"))\n\((a["events"] as? [String] ?? []).joined(separator: "\n"))")
        XCTAssertEqual(number(a, "criteria_set_count"), 1, "set once")
        XCTAssertEqual(number(a, "criteria_deleted_count"), 0, "not cleared")
        XCTAssertEqual(number(a, "switches"), 1, "one mode switch")
        XCTAssertEqual(a["criteria_set"] as? Bool, true, "set on the window")
        XCTAssertEqual(a["criteria_app"] as? Bool, true)

        // End of playback: Menu, released after 2 s
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 0.8)
        if element(app, "back").exists { remote.press(.menu) }
        Thread.sleep(forTimeInterval: 3.5)
        let e = try display()
        print("DISPLAY after end: set \(e["criteria_set"] ?? "-"), cleared \(number(e, "criteria_deleted_count"))")
        XCTAssertEqual(number(e, "criteria_deleted_count"), 1, "released once at the end")
        XCTAssertEqual(e["criteria_set"] as? Bool, false)
        XCTAssertTrue((e["events"] as? [String] ?? []).contains { $0.contains("Criteria cleared (reason: playback view closed)") })
    }
}

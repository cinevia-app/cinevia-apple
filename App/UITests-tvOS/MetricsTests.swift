import XCTest

/// Playback metrics overlay (task Engine 52): launch argument `-measuredValues`, panel at top right with network,
/// demuxer, buffer, hitches, dropped frames and CPU, refreshed every second. Medium as in SeekTests
/// (build/seek/long.mkv) or an address via `CINEVIA_MEASUREMENT_MEDIA` (such as the Blu-ray image on the range-server).
@MainActor
final class MetricsTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    func testMetricsPanelShowsNumbers() throws {
        guard let medium = env["CINEVIA_MEASUREMENT_MEDIA"] ?? env["CINEVIA_SEEK_MEDIA"] else {
            throw XCTSkip("CINEVIA_SEEK_MEDIA missing (build/seek/long.mkv)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-open", medium, "-metrics", "-control-port", "47898", "-control-token", "t",
                               "-setup-hints", "off"]
        app.launch()
        let panel = app.descendants(matching: .any).matching(identifier: "playback_metrics").firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 30), "Metrics panel")
        // After two seconds of playback numbers are shown (the first measurement needs a comparison)
        let numbers = NSPredicate(format: "label CONTAINS 'Demux' AND label CONTAINS 'Buffer' AND label CONTAINS 'CPU'")
        expectation(for: numbers, evaluatedWith: panel)
        waitForExpectations(timeout: 20)
        print("METRICS-PANEL \(panel.label)")
        XCTAssertFalse(panel.label.contains("waiting for playback"))
    }
}

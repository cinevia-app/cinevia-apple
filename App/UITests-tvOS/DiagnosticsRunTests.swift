import XCTest

/// Unattended measurement run (task Engine 53, DiagnosticsRun.swift): launched with launch arguments only, the app plays
/// the title for the duration, returns to the start screen and writes `Documents/Diagnostics/last-run.json`, the log
/// (JSON Lines) and frames. Against the demo server (scripts/demo-server.sh, tit-2001 is 10 s long):
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/DiagnosticsRunTests
///
/// In the simulator the test reads the files from the app's container (a sibling of its own container); on the device
/// `scripts/device-measure.sh` fetches them.
@MainActor
final class DiagnosticsRunTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func testPlayWithLogAndBackToStart() throws {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        let beginning = Date()
        let app = XCUIApplication()
        // No setup notices/profile choice arguments: the measurement run turns off the start cards itself
        app.launchArguments = ["-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-metrics",
                               "-diag.play", "tit-2001", "-diag.duration", "5", "-diag.log", "1", "-diag.frames", "2",
                               "-app.hls_disc_image", "NO"]
        app.launch()
        // Playback running (metrics panel), then the start screen
        XCTAssertTrue(element(app, "playback_metrics").waitForExistence(timeout: 40), "Playback starts without input")
        XCTAssertTrue(element(app, "start_play").waitForExistence(timeout: 40), "back to start after the duration")
        XCTAssertFalse(element(app, "playback_metrics").exists, "Playback ended")

        // The summary follows the start screen (last frame, then file): wait up to 20 s
        var found: URL?
        for _ in 0..<40 where found == nil {
            found = try diagnosticsFolder(since: beginning)
            if found == nil { Thread.sleep(forTimeInterval: 0.5) }
        }
        let folder = try XCTUnwrap(found, "finished last-run.json in the app container")
        let z = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("last-run.json"))) as? [String: Any])
        print("LAST-RUN \(z)")
        XCTAssertEqual(z["result"] as? String, "ok")
        XCTAssertEqual(z["title_id"] as? String, "tit-2001")
        XCTAssertEqual(z["method"] as? String, "own")
        XCTAssertEqual(z["path_reason"] as? String, "app.hls_disc_image off")
        XCTAssertGreaterThanOrEqual(z["seconds"] as? Int ?? 0, 2, "Measured seconds")
        XCTAssertNotNil(z["frame_lead_s"] as? [String: Any])
        XCTAssertEqual(z["app_state_at_start"] as? String, "active")
        XCTAssertEqual(z["phase"] as? String, "done")
        XCTAssertGreaterThanOrEqual(z["images"] as? Int ?? 0, 2)

        let name = try XCTUnwrap(z["proto"] as? String)
        let lines = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8).split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        XCTAssertEqual(lines.first?["kind"] as? String, "header", "Header first")
        XCTAssertNotNil(lines.first?["configuration"] as? String)
        XCTAssertEqual(lines.last?["kind"] as? String, "summary", "Summary last")
        let events = Set(lines.compactMap { $0["event"] as? String })
        for e in ["phase", "start", "negotiate", "mode", "end", "page", "image"] { XCTAssertTrue(events.contains(e), "Event \(e)") }
        XCTAssertGreaterThanOrEqual(lines.filter { $0["kind"] as? String == "metrics" }.count, 2)
        let images = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("frames").path)
        XCTAssertFalse(images.filter { $0.hasSuffix(".jpg") }.isEmpty)
    }

    /// The app's diagnostics folder in the simulator: among the siblings of its own container, the one with the newest
    /// `last-run.json` (written after `since`)
    func diagnosticsFolder(since: Date) throws -> URL? {
        let fm = FileManager.default
        let own = URL(fileURLWithPath: NSHomeDirectory())
        let all = (try? fm.contentsOfDirectory(at: own.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        var best: (URL, Date)?
        for c in all {
            for part in ["Documents/Diagnostics", "Library/Caches/Diagnostics"] {
                let o = c.appendingPathComponent(part)
                let d = o.appendingPathComponent("last-run.json")
                guard let a = try? fm.attributesOfItem(atPath: d.path), let m = a[.modificationDate] as? Date, m >= since else { continue }
                // Only a finished run counts
                guard let z = try? JSONSerialization.jsonObject(with: Data(contentsOf: d)) as? [String: Any],
                      z["result"] as? String != "running" else { continue }
                if best == nil || m > best!.1 { best = (o, m) }
            }
        }
        return best?.0
    }
}

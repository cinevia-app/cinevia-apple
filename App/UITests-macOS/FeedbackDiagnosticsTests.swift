import XCTest

/// Feedback & Support with diagnostics attachment (Mac): after a few seconds of playback Help > Feedback & Support, the
/// "Attach diagnostics" checkbox is on, the preview shows app, device, server, display mode and DIAGNOSE lines, but no
/// tokens and no user paths; off and on again. Nothing is sent (that would create a real ticket).
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_SEEK_MEDIA=$PWD/build/seek/long.mkv \
///       xcodebuild test … -scheme Cinevia-macOS -only-testing:Cinevia-macOS-UITests/FeedbackDiagnosticsTests
@MainActor
final class FeedbackDiagnosticsTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_893

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func diagnosis() throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/diagnostics")!, timeoutInterval: 15)
        r.setValue("Bearer uitest-secret", forHTTPHeaderField: "Authorization")
        var data: Data?
        let done = expectation(description: "diagnose")
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 20)
        return try XCTUnwrap(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
    }

    func checkClean(_ text: String, _ location: String) {
        for forbidden in ["/Users/", "Bearer ", "uitest-secret", NSUserName()] where !forbidden.isEmpty {
            XCTAssertFalse(text.contains(forbidden), "\(location): \(forbidden) in the attachment")
        }
        for needed in ["App: ", "Device: ", "Server: ", "Display mode: ", "DIAGNOSE "] {
            XCTAssertTrue(text.contains(needed), "\(location): \(needed) missing")
        }
    }

    func testPreviewAndCheckmark() throws {
        guard let demo = env["CINEVIA_DEMO"], let medium = env["CINEVIA_SEEK_MEDIA"] else {
            throw XCTSkip("CINEVIA_DEMO and CINEVIA_SEEK_MEDIA missing")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", "demo", "-open", medium, "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", "uitest-secret"]
        app.launch()
        app.activate()
        XCTAssertTrue(element(app, "play_pause").waitForExistence(timeout: 30), "Playback")
        Thread.sleep(forTimeInterval: 64)

        // Via the control API: what would be attached
        let attachment = try XCTUnwrap(diagnosis()["feedback_attachment"] as? String)
        print("FEEDBACK attachment (control API), \(attachment.count) characters:\n\(attachment.prefix(900))")
        checkClean(attachment, "Control API")
        XCTAssertGreaterThanOrEqual(attachment.components(separatedBy: "\nDIAGNOSE ").count - 1, 4, "several DIAGNOSE lines")
        XCTAssertLessThanOrEqual(attachment.count, 9_800, "fits into one message")
        XCTAssertTrue(attachment.contains("Last 60 DIAGNOSE lines"), "after one minute all 60 lines, untruncated")

        // Form: Help > Feedback & Support
        let help = app.menuBars.menuBarItems["Hilfe"].exists ? app.menuBars.menuBarItems["Hilfe"] : app.menuBars.menuBarItems["Help"]
        help.click()
        let point = app.menuBars.menuItems["Feedback & Support…"]
        XCTAssertTrue(point.waitForExistence(timeout: 3), "Feedback menu item")
        point.click()
        let checkmark = element(app, "feedback_diagnose")
        XCTAssertTrue(checkmark.waitForExistence(timeout: 5), "Attach diagnostics checkbox")
        print("FEEDBACK checkbox: \(checkmark.value ?? "-")")
        XCTAssertEqual("\(checkmark.value ?? "")", "1", "On by default")
        Thread.sleep(forTimeInterval: 1)
        element(app, "feedback_diagnose_preview").click()
        let text = element(app, "feedback_diagnose_text")
        XCTAssertTrue(text.waitForExistence(timeout: 5), "Preview")
        let wasShown = "\(text.value ?? "")".isEmpty ? text.label : "\(text.value ?? "")"
        print("FEEDBACK preview, \(wasShown.count) characters")
        checkClean(wasShown, "Preview")
        element(app, "feedback_diagnose_done").click()
        XCTAssertTrue(text.waitForNonExistence(timeout: 3))

        // Off: preview disabled, setting off; on again
        checkmark.click()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual("\(checkmark.value ?? "")", "0", "off")
        XCTAssertFalse(element(app, "feedback_diagnose_preview").isEnabled, "Preview disabled without attachment")
        checkmark.click()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual("\(checkmark.value ?? "")", "1", "on again")
    }
}

import XCTest

/// Pairing for new users (task Engine 56) against the demo server (`scripts/demo-server.sh`, http://127.0.0.1:8799,
/// token "demo"): explanation with device name, three ways to the code, wrong code -> message right at the field and
/// visible above the keyboard, field empty; then the right code (from the demo server's `GET /pairing`) -> library.
///
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test … -only-testing:Cinevia-iOS-UITests/PairingFlowTests
@MainActor
final class PairingFlowTests: XCTestCase {
    nonisolated var demo: String { ProcessInfo.processInfo.environment["CINEVIA_DEMO"] ?? "http://127.0.0.1:8799" }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Pending pairings of the demo server: (device name, code)
    nonisolated static func waiting(_ demo: String) async throws -> [(String, String)] {
        var r = URLRequest(url: URL(string: demo + "/api/v2/pairing")!)
        r.setValue("Bearer demo", forHTTPHeaderField: "Authorization")
        let (d, _) = try await URLSession.shared.data(for: r)
        let j = try JSONSerialization.jsonObject(with: d) as? [String: Any]
        return (j?["items"] as? [[String: Any]] ?? []).compactMap { e in
            guard let n = e["device_name"] as? String, let c = e["code"] as? String else { return nil }
            return (n, c)
        }
    }

    func testPairWithExplanationAndFieldError() async throws {
        guard (try? await Self.waiting(demo)) != nil else { throw XCTSkip("Demo server at \(demo) is not running") }
        let app = XCUIApplication()
        app.launchArguments = ["-without-server", "-restore", "off"]
        app.launch()
        let address = app.textFields["server_address"]
        XCTAssertTrue(address.waitForExistence(timeout: 15), "Find server")
        // Below the invitation, so outside the picture on small screens
        for _ in 0..<4 where !element(app, "help_server").exists { app.swipeUp() }
        XCTAssertTrue(element(app, "help_server").exists, "Link: No server yet?")
        for _ in 0..<4 where !address.isHittable { app.swipeDown() }
        address.tap()
        address.typeText(demo + "\n")
        let field = app.textFields["code"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), "Code field after connecting")
        XCTAssertTrue(element(app, "pairing_explanation").exists, "Explanation of what the code is")
        let name = element(app, "pairing_device_name")
        XCTAssertTrue(name.exists, "Device name under which the server shows the code")
        let waiting = try await Self.waiting(demo)
        let device = try XCTUnwrap(waiting.first { name.label.contains("„\($0.0)“") || name.label.contains("“\($0.0)”") },
                                   "The named device (\(name.label)) is listed on the server: \(waiting.map(\.0))")
        // Ways to the code (below, only present after scrolling)
        for id in ["server_page_open", "command_pairing", "path_mcp", "help_pair"] {
            for _ in 0..<6 where !element(app, id).exists { app.swipeUp() }
            XCTAssertTrue(element(app, id).exists, "Way to the code: \(id)")
        }
        // Wrong code: message at the field, visible with the keyboard open, field empty, focus stays
        let wrong = device.1 == "000000" ? "111111" : "000000"
        for _ in 0..<6 where !field.isHittable { app.swipeDown() }
        field.tap()
        field.typeText(wrong)
        let confirm = element(app, "confirm")
        XCTAssertTrue(confirm.isHittable, "Confirm above the keyboard")
        confirm.tap()
        let message = element(app, "pairing_message")
        XCTAssertTrue(message.waitForExistence(timeout: 10), "Message at the code field")
        XCTAssertTrue(message.isHittable, "Message visible (not under the keyboard): \(message.frame)")
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists { XCTAssertLessThanOrEqual(message.frame.maxY, keyboard.frame.minY + 1, "Message above the keyboard") }
        // When empty the field reports its placeholder "Code (6 digits)" as value
        XCTAssertFalse((field.value as? String ?? "").contains(wrong), "Field empty after error: \(field.value ?? "-")")
        print("PAIRING message: \(message.label) frame \(message.frame), keyboard \(keyboard.exists ? "\(keyboard.frame)" : "closed")")
        // Right code
        if !keyboard.exists { field.tap() }
        field.typeText(device.1)
        confirm.tap()
        let library = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 30), "Library after pairing")
    }
}

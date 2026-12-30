import XCTest

/// Invitations against a real server with an away port. The runner creates them beforehand (each works once):
///
///     TEST_RUNNER_CINEVIA_INVITE_ADDRESS=host:port (default 127.0.0.1:48443)
///     TEST_RUNNER_CINEVIA_INVITE_CODE=… TEST_RUNNER_CINEVIA_INVITE_LINK=… xcodebuild test … -only-testing:Cinevia-iOS-UITests/InvitationTests
@MainActor
final class InvitationTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func value(_ n: String) throws -> String {
        guard let v = ProcessInfo.processInfo.environment[n], !v.isEmpty else { throw XCTSkip("\(n) not set") }
        return v
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-without-server", "-restore", "off"]
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func expectLibrary(_ app: XCUIApplication) {
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "Library after the invitation")
        shot("library")
    }

    func testCode() throws {
        let code = try value("CINEVIA_INVITE_CODE")
        let app = launch()
        let field = app.textFields["invitation"]
        for _ in 0..<4 where !field.waitForExistence(timeout: 5) || !field.isHittable { app.swipeUp() }
        field.tap()
        // One wrong character is noticed without asking the server
        field.typeText("0000-0000-0000-0001\n")
        XCTAssertTrue(app.descendants(matching: .any)["invitation_message"].waitForExistence(timeout: 5), "Message at the field")
        shot("wrong code")
        // At the end of the text: a tap in the middle would leave characters behind the cursor
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 24))
        field.typeText(code.replacingOccurrences(of: "-", with: "").lowercased() + "\n")
        expectLibrary(app)
        app.buttons["Play"].firstMatch.tap()
        sleep(12)
        shot("playing")
    }

    func testLinkAsksFirst() throws {
        let link = try value("CINEVIA_INVITE_LINK")
        let address = ProcessInfo.processInfo.environment["CINEVIA_INVITE_ADDRESS"] ?? "127.0.0.1:48443"
        let app = launch()
        XCTAssertTrue(app.textFields["server_address"].waitForExistence(timeout: 15))
        app.open(try XCTUnwrap(URL(string: link)))
        // Buttons of a system alert carry no identifier
        let connect = app.alerts.buttons["Connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 15), "Question before connecting")
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", address)).firstMatch.exists, "The question names the address")
        shot("question")
        connect.tap()
        expectLibrary(app)
    }

    /// "Set Up an Apple TV": code to type and, with a camera, the scanner
    func testSetUpAnAppleTV() throws {
        let link = try value("CINEVIA_INVITE_LINK")
        let app = launch()
        XCTAssertTrue(app.textFields["server_address"].waitForExistence(timeout: 15))
        app.open(try XCTUnwrap(URL(string: link)))
        let b = app.alerts.buttons["Set Up an Apple TV"]
        XCTAssertTrue(b.waitForExistence(timeout: 15))
        shot("question")
        b.tap()
        XCTAssertTrue(app.staticTexts["tv_code"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["tv_code"].label.count, 24)
        shot("set up an Apple TV")
        app.buttons["tv_done"].tap()
        XCTAssertTrue(app.staticTexts["tv_code"].waitForNonExistence(timeout: 10), "Closed")
    }

    /// A device that already uses the server is offered to pass the invitation on. Run after `testLinkAsksFirst`, which
    /// leaves the pairing behind, with a second invitation.
    func testShareFirst() throws {
        let link = try value("CINEVIA_INVITE_SECOND_LINK")
        let app = XCUIApplication()
        app.launchArguments = ["-restore", "off", "-setup-hints", "off", "-profile-picker", "off"]
        app.launch()
        sleep(5)
        app.open(try XCTUnwrap(URL(string: link)))
        let b = app.alerts.buttons["Share …"]
        XCTAssertTrue(b.waitForExistence(timeout: 15))
        XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS 'already uses that server'")).firstMatch.exists, "Says that connecting uses it up")
        XCTAssertLessThan(b.frame.minY, app.alerts.buttons["Connect"].frame.minY, "Sharing comes first")
        shot("known server")
        b.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15), "The system's share sheet")
        shot("share sheet")
    }
}

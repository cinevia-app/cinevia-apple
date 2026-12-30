import XCTest

/// Invitation link on the Apple TV against a real server with an away port: the app asks first, Select connects. The
/// question is a system alert, so only the remote can answer it. The runner creates the invitation beforehand (works once):
///
///     TEST_RUNNER_CINEVIA_INVITE_ADDRESS=host:port TEST_RUNNER_CINEVIA_INVITE_LINK=cinevia://connect#… \
///     xcodebuild test … -only-testing:Cinevia-tvOS-UITests/InvitationTests
///
/// With `TEST_RUNNER_CINEVIA_INVITE_KEEP=1` the servers already paired stay known.
@MainActor
final class InvitationTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testLinkAsksFirst() throws {
        let env = ProcessInfo.processInfo.environment
        guard let link = env["CINEVIA_INVITE_LINK"], !link.isEmpty else { throw XCTSkip("CINEVIA_INVITE_LINK not set") }
        let address = env["CINEVIA_INVITE_ADDRESS"] ?? "127.0.0.1:48443"
        let app = XCUIApplication()
        app.launchArguments = ["-restore", "off", "-setup-hints", "off", "-profile-picker", "off"]
        // On a real device the pairing at home stays: the new server is added next to it
        if env["CINEVIA_INVITE_KEEP"] == nil { app.launchArguments.append("-without-server") }
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        app.open(try XCTUnwrap(URL(string: link)))
        let question = app.alerts.firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 15), "Question before connecting")
        XCTAssertTrue(question.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", address)).firstMatch.exists, "The question names the address")
        XCUIRemote.shared.press(.select)
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "Library after the invitation")
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "library"
        a.lifetime = .keepAlways
        add(a)
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// In a list the row has the focus, not the button in it.
    private func isFocused(_ e: XCUIElement) -> Bool {
        guard e.exists else { return false }
        if e.hasFocus { return true }
        let f = XCUIApplication().descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        return f.exists && f.frame.height < 200 && f.frame.contains(CGPoint(x: e.frame.midX, y: e.frame.midY))
    }

    private func press(until e: XCUIElement, _ key: XCUIRemote.Button = .down, atMost: Int = 60) -> Bool {
        for _ in 0..<atMost {
            if isFocused(e) { return true }
            XCUIRemote.shared.press(key)
            usleep(400_000)
        }
        return isFocused(e)
    }

    private func value(_ n: String) throws -> String {
        guard let v = ProcessInfo.processInfo.environment[n], !v.isEmpty else { throw XCTSkip("\(n) not set") }
        return v
    }

    /// Settings ▸ "Invite Someone": code and QR code, then the invitation is withdrawn. Needs a token with the permission `invite`.
    func testInviteSomeone() throws {
        let server = try value("CINEVIA_INVITE_HOME"), token = try value("CINEVIA_INVITE_TOKEN")
        let app = XCUIApplication()
        app.launchArguments = ["-restore", "off", "-setup-hints", "off", "-profile-picker", "off", "-server", server, "-server-token", token]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        sleep(4)
        app.open(try XCTUnwrap(URL(string: "cinevia://settings")))
        let create = app.buttons["invite_create"]
        XCTAssertTrue(press(until: create), "Way to the button")
        shot("invite section")
        XCUIRemote.shared.press(.select)
        let done = app.buttons["invited_done"]
        XCTAssertTrue(done.waitForExistence(timeout: 15), "Invitation on the screen")
        XCTAssertEqual(app.staticTexts["invited_code"].label.count, 24, "Code with 20 characters in five groups")
        shot("invited")
        sleep(6)
        XCTAssertTrue(done.exists, "The invitation stays on the screen")
        XCTAssertTrue(press(until: app.buttons["invited_withdraw"], atMost: 5))
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(done.waitForNonExistence(timeout: 10), "Withdrawn and gone from the screen")
    }

    /// "Set Up with iPhone": the runner reads the code from a screenshot and hands the invitation over (`handover`).
    func testSetUpWithPhone() throws {
        guard ProcessInfo.processInfo.environment["CINEVIA_INVITE_HANDOVER"] != nil else { throw XCTSkip("CINEVIA_INVITE_HANDOVER not set") }
        let app = XCUIApplication()
        app.launchArguments = ["-restore", "off", "-setup-hints", "off", "-profile-picker", "off", "-without-server"]
        app.launch()
        XCTAssertTrue(press(until: app.buttons["receive"]), "Way to the button")
        shot("server page")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.buttons["receive_cancel"].waitForExistence(timeout: 10), "Code on the screen")
        shot("receive")
        let question = app.alerts.firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 90), "Question after the hand over")
        shot("question")
        XCUIRemote.shared.press(.select)
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "Library after the hand over")
    }

    /// The owner approves new devices: the app waits; the runner approves about 15 s after the redemption.
    func testWaitsForApproval() throws {
        let link = try value("CINEVIA_INVITE_APPROVAL_LINK")
        let app = XCUIApplication()
        app.launchArguments = ["-restore", "off", "-setup-hints", "off", "-profile-picker", "off", "-without-server"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 15))
        app.open(try XCTUnwrap(URL(string: link)))
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 15))
        XCUIRemote.shared.press(.select)
        let cancel = app.buttons["approval_cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 20), "Waiting page")
        shot("waiting")
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 60), "Continues by itself")
        let tile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 30), "Library after the approval")
        shot("approved")
    }
}

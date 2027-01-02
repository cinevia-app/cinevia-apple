import XCTest

/// Kids area by touch against a real server without children (see App/UITests-tvOS/KidsTests.swift for the server): setup,
/// the parents go through the titles without a rating, the child's view has no settings, the parent PIN leads out.
///
///     TEST_RUNNER_CINEVIA_SERVER=http://… TEST_RUNNER_CINEVIA_TOKEN=… xcodebuild test … -only-testing:Cinevia-iOS-UITests/KidsTests
@MainActor
final class KidsTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let pin = "4711"

    override func setUp() async throws { continueAfterFailure = false }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func first(_ app: XCUIApplication, _ prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
    }

    func tap(_ app: XCUIApplication, _ e: XCUIElement, _ name: String) {
        if !e.waitForExistence(timeout: 10) || !e.isHittable { app.swipeUp(velocity: .slow) }
        if !e.exists { picture(app, "lost-\(name)") }
        XCTAssertTrue(e.waitForExistence(timeout: 5), name)
        e.tap()
        Thread.sleep(forTimeInterval: 0.8)
    }

    func tap(_ app: XCUIApplication, _ id: String) { tap(app, element(app, id), id) }

    func type(_ app: XCUIApplication, _ id: String, _ text: String) {
        tap(app, id)
        app.typeText(text)
    }

    func picture(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Back inside the settings sheet; the bar of the page behind it comes first
    func back(_ app: XCUIApplication) {
        let bars = app.navigationBars.allElementsBoundByIndex
        let sheet = bars.last { $0.buttons.matching(identifier: "BackButton").firstMatch.exists } ?? bars.last { $0.buttons.firstMatch.exists }
        sheet?.buttons.firstMatch.tap()
        Thread.sleep(forTimeInterval: 0.8)
    }

    func toSettings(_ app: XCUIApplication) {
        // On the iPhone the button sits on the first page
        for _ in 0..<4 where !element(app, "settings").isHittable { app.navigationBars.buttons.element(boundBy: 0).tap(); Thread.sleep(forTimeInterval: 0.8) }
        tap(app, "settings")
    }

    func testChildByTouch() throws {
        guard let s = env["CINEVIA_SERVER"], let t = env["CINEVIA_TOKEN"], let unrated = env["CINEVIA_KIDS_TITLE"] else {
            throw XCTSkip("CINEVIA_SERVER, CINEVIA_TOKEN, CINEVIA_KIDS_TITLE missing")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", s, "-server-token", t, "-setup-hints", "off", "-restore", "off", "-profile-picker", "off"]
        app.launch()
        Thread.sleep(forTimeInterval: 8)
        toSettings(app)
        tap(app, "kids_open")
        type(app, "kids_name", "Mia")
        picture(app, "01-name")
        tap(app, "kids_continue")
        picture(app, "02-age")
        tap(app, "kids_age:6")
        type(app, "kids_new_pin", pin)
        type(app, "kids_new_pin_again", pin)
        picture(app, "03-pin")
        tap(app, "kids_create")
        XCTAssertTrue(element(app, "kids_later").waitForExistence(timeout: 15), "child created")
        picture(app, "04-done")
        tap(app, "kids_later")
        picture(app, "05-list")
        tap(app, "kids_unrated")
        XCTAssertTrue(element(app, "kids_release:\(unrated)").waitForExistence(timeout: 10))
        picture(app, "06-unrated")
        tap(app, "kids_release:\(unrated)")
        XCTAssertTrue(element(app, "kids_release:\(unrated)").waitForNonExistence(timeout: 10), "decided titles leave the list")
        back(app)
        tap(app, first(app, "kids_child:"), "kids_child")
        picture(app, "07-child")
        tap(app, "kids_decisions")
        XCTAssertTrue(element(app, "kids_decision:\(unrated)").waitForExistence(timeout: 10), "decision listed")
        picture(app, "08-decisions")
        back(app)
        tap(app, "kids_start")
        Thread.sleep(forTimeInterval: 5)
        picture(app, "09-child-view")
        XCTAssertFalse(element(app, "settings").exists && element(app, "address").exists, "the child starts with the films")

        toSettings(app)
        picture(app, "10-child-settings")
        XCTAssertTrue(element(app, "kids_parents").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "kids_open").exists, "no settings for the child")
        tap(app, "kids_parents")
        XCTAssertTrue(element(app, "profile_picker").waitForExistence(timeout: 5))
        tap(app, first(app, "profile:"), "adult")
        type(app, "profile_pin", pin)
        picture(app, "11-parent-pin")
        tap(app, "profile_pin_ok")
        XCTAssertTrue(element(app, "profile_picker").waitForNonExistence(timeout: 10), "parent PIN leaves the child profile")
    }
}

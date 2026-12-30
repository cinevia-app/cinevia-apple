import XCTest

/// Kids area with the remote against a real server without children: setup in three steps, the child's view, leaving it only
/// with the parent PIN, releasing a film on its page, switching off. The demo server has no kids area.
///
///     TEST_RUNNER_CINEVIA_SERVER=http://… TEST_RUNNER_CINEVIA_TOKEN=… xcodebuild test … -only-testing:Cinevia-tvOS-UITests/KidsTests
///
/// The server needs titles rated 0/6, one above 6 and one without a rating (TEST_RUNNER_CINEVIA_KIDS_TITLE, its title ID).
@MainActor
final class KidsTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let pin = "4711"

    override func setUp() async throws { continueAfterFailure = false }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.label))"
    }

    func press(_ b: XCUIRemote.Button) { remote.press(b); Thread.sleep(forTimeInterval: 0.7) }

    /// Moves the focus until `id` has it
    func go(_ app: XCUIApplication, _ id: String, _ b: XCUIRemote.Button = .down, tries: Int = 25) {
        var way: [String] = []
        for _ in 0..<tries {
            let f = focus(app)
            if f == id { return }
            way.append(f)
            press(b)
        }
        picture(app, "lost-\(id)")
        XCTFail("no focus on \(id): \(way)")
    }

    func type(_ app: XCUIApplication, _ id: String, _ text: String) {
        go(app, id)
        press(.select)
        app.typeText(text)
        press(.menu)
        Thread.sleep(forTimeInterval: 0.8)
    }

    func picture(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func start(_ s: String, _ t: String, _ more: [String] = []) -> XCUIApplication {
        let a = XCUIApplication()
        a.launchArguments = ["-app.home", "library", "-server", s, "-server-token", t, "-setup-hints", "off", "-restore", "off"] + more
        a.launch()
        return a
    }

    func open(_ link: String) throws {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:47904/api/v2/link")!, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(#"{"url":"\#(link)"}"#.utf8)
        let done = expectation(description: link)
        var status = 0
        URLSession.shared.dataTask(with: r) { _, a, _ in status = (a as? HTTPURLResponse)?.statusCode ?? 0; done.fulfill() }.resume()
        wait(for: [done], timeout: 20)
        XCTAssertEqual(status, 200)
    }

    func openSettings(_ app: XCUIApplication) {
        // The settings tab is the last one of the bar
        for _ in 0..<5 { press(.up) }
        for _ in 0..<8 { press(.right) }
    }

    func testChildFromSetupToSwitchingOff() throws {
        guard let s = env["CINEVIA_SERVER"], let t = env["CINEVIA_TOKEN"], let unrated = env["CINEVIA_KIDS_TITLE"] else {
            throw XCTSkip("CINEVIA_SERVER, CINEVIA_TOKEN, CINEVIA_KIDS_TITLE missing")
        }
        var app = start(s, t, ["-profile-picker", "on"])
        Thread.sleep(forTimeInterval: 8)
        picture(app, "01-library")
        openSettings(app)
        go(app, "settings_open")
        press(.select)
        Thread.sleep(forTimeInterval: 1)
        go(app, "kids_open")
        picture(app, "02-settings")
        press(.select)

        // Name, age, PIN
        type(app, "kids_name", "Mia")
        picture(app, "03-name")
        go(app, "kids_continue")
        press(.select)
        Thread.sleep(forTimeInterval: 1)
        picture(app, "04-age")
        for _ in 0..<20 where focus(app) != "kids_age:6" { press(.right) }
        if focus(app) != "kids_age:6" { go(app, "kids_age:6") }
        press(.select)
        type(app, "kids_new_pin", pin)
        type(app, "kids_new_pin_again", pin)
        picture(app, "05-pin")
        go(app, "kids_create")
        press(.select)
        XCTAssertTrue(element(app, "kids_start").waitForExistence(timeout: 15), "child created")
        picture(app, "06-done")
        go(app, "kids_later")
        press(.select)
        Thread.sleep(forTimeInterval: 1.5)
        picture(app, "07-list")

        // The child's page, then the device as Mia
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'kids_child:'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        go(app, row.identifier)
        press(.select)
        Thread.sleep(forTimeInterval: 1)
        picture(app, "08-child")
        go(app, "kids_start")
        press(.select)
        Thread.sleep(forTimeInterval: 6)
        picture(app, "09-child-library")
        XCTAssertFalse(element(app, "settings_profile").exists, "the child starts with the films")
        XCTAssertFalse(element(app, "title:\(unrated)").exists, "a title without a rating is hidden")

        // The way out: nothing but "For Parents", and only with the PIN
        openSettings(app)
        picture(app, "10-child-settings")
        XCTAssertFalse(element(app, "settings_open").exists, "no settings for the child")
        go(app, "settings_profile")
        press(.select)
        XCTAssertTrue(element(app, "profile_picker").waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        for _ in 0..<3 { press(.left) }
        let adult = focus(app)
        press(.select)
        Thread.sleep(forTimeInterval: 1)
        picture(app, "11-parent-pin")
        XCTAssertTrue(element(app, "profile_pin").exists, "PIN asked for \(adult)")
        // The last field typed into keeps the keyboard; a wrong PIN stays here
        press(.select)
        app.typeText("0000")
        press(.menu)
        go(app, "profile_pin_ok")
        press(.select)
        XCTAssertTrue(element(app, "profile_message").waitForExistence(timeout: 8), "wrong PIN refused")
        picture(app, "12-wrong-pin")
        XCTAssertEqual(focus(app), "profile_pin", "ready for the next try")
        press(.select)
        app.typeText(pin)
        press(.menu)
        go(app, "profile_pin_ok")
        press(.select)
        XCTAssertTrue(element(app, "profile_picker").waitForNonExistence(timeout: 10), "right PIN leaves the child profile")

        // Release the film without a rating on its page
        app.terminate()
        app = start(s, t, ["-profile-picker", "off", "-control-port", "47904", "-control-token", "t"])
        Thread.sleep(forTimeInterval: 8)
        try open("cinevia://title/\(unrated)")
        XCTAssertTrue(element(app, "kids_release").waitForExistence(timeout: 20), "button on the page")
        picture(app, "13-title")
        for _ in 0..<6 where focus(app) != "kids_release" { press(.right) }
        XCTAssertEqual(focus(app), "kids_release")
        press(.select)
        type(app, "kids_pin", pin)
        go(app, "kids_pin_ok")
        press(.select)
        let visible = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'kids_visible:'")).firstMatch
        XCTAssertTrue(visible.waitForExistence(timeout: 8))
        go(app, visible.identifier)
        press(.select)
        XCTAssertTrue(element(app, "kids_by_age").waitForExistence(timeout: 8), "decision stored")
        picture(app, "14-released")
    }
}

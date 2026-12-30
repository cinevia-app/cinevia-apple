import XCTest

/// Setup hint "Match frame rate and HDR" in the tvOS simulator (there "Match Content" is always off):
/// card at launch with focus on "Open Settings", where the button leads (Settings app, read out via
/// accessibility), return (card stays, because still off), Later, card before the first playback, badge
/// and "Why 60 Hz?" in the control bar, state in the settings.
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/SetupTests
@MainActor
final class SetupTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func start(_ extra: [String] = []) throws -> XCUIApplication {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "start", "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo",
                               "-setup-hints", "on", "-app.hints_off", ""] + extra
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    @discardableResult
    func pressButton(_ app: XCUIApplication, _ key: XCUIRemote.Button, _ n: Int = 1) -> String {
        for _ in 0..<n {
            remote.press(key)
            Thread.sleep(forTimeInterval: 0.6)
        }
        let f = focus(app)
        print("FOCUS after \(key.rawValue): \(f)")
        return f
    }

    func testCardAtLaunchAndSettings() throws {
        let app = try start()
        XCTAssertTrue(element(app, "hint:content_adjust").waitForExistence(timeout: 30), "Card at launch")
        for id in ["hint_step:1", "hint_step:2", "hint_step:3", "hint_step:4", "hint_frame", "hint_later"] {
            XCTAssertTrue(element(app, id).exists, id)
        }
        print("CARD steps: " + (1...4).map { element(app, "hint_step:\($0)").label }.joined(separator: " | "))
        print("CARD image: \(element(app, "hint_frame").label)")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(focus(app), "hint_settings", "Focus on Open Settings")
        // Accessibility of the card (findings as AUDIT lines, see docs/accessibility.md)
        var findings: [String] = []
        try app.performAccessibilityAudit { issue in
            let z = "\(issue.auditType.rawValue) | \(issue.element?.identifier ?? "-") | \(issue.element?.label ?? "") | \(issue.compactDescription)"
            print("AUDIT setup | \(z)")
            findings.append(z)
            return true
        }
        print("AUDIT setup: \(findings.count) findings")

        // Open Settings: where does openSettingsURLString lead?
        pressButton(app, .select)
        let settings = XCUIApplication(bundleIdentifier: "com.apple.TVSettings")
        let front = settings.wait(for: .runningForeground, timeout: 15)
        print("SETTINGS in front: \(front)")
        if front {
            Thread.sleep(forTimeInterval: 2)
            let cells = settings.cells.allElementsBoundByIndex.prefix(30).map { "\($0.identifier)=\($0.label)" }
            print("SETTINGS cells: " + cells.joined(separator: " | "))
            let texts = settings.staticTexts.allElementsBoundByIndex.prefix(30).map(\.label)
            print("SETTINGS texts: " + texts.joined(separator: " | "))
            let navIDs = settings.navigationBars.allElementsBoundByIndex.map(\.identifier)
            print("SETTINGS navigation bars: \(navIDs)")
        }
        XCTAssertTrue(front, "Settings app in front")

        // Back to the app: still off, so the card stays
        app.activate()
        XCTAssertTrue(element(app, "hint:content_adjust").waitForExistence(timeout: 10), "Card after returning (still off)")
        XCTAssertFalse(element(app, "hint_done").exists, "no Done while off")

        // Later (second button)
        XCTAssertEqual(pressButton(app, .down), "hint_later")
        pressButton(app, .select)
        XCTAssertTrue(element(app, "hint:content_adjust").waitForNonExistence(timeout: 5), "Card closed after Later")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:'")).firstMatch
            .waitForExistence(timeout: 20), "Library")

        // App settings: state red, instructions, Don't ask again
        // tvOS loses the identifier on toolbar buttons; there the label counts
        let isSettings = { (k: String) in k == "settings" || k == "(9 Einstellungen)" || k == "(9 Settings)" }  // language-check: german-data (German interface)
        // Settings are the last tab; Menu leads into the tab bar, there to the right, and down to the button that opens them
        var f = pressButton(app, .menu)
        for _ in 0..<12 where !isSettings(f) { f = pressButton(app, f.hasPrefix("(9 ") ? .right : .up) }
        XCTAssertTrue(isSettings(f), "Settings: \(f)")
        XCTAssertEqual(pressButton(app, .down), "settings_open")
        pressButton(app, .select)
        let state = element(app, "setup:content_adjust")
        XCTAssertTrue(state.waitForExistence(timeout: 10), "State in the settings")
        print("SETTINGS state: \(state.label)")
        XCTAssertTrue(element(app, "setup_show:content_adjust").exists, "Show instructions")
        XCTAssertTrue(element(app, "setup_off:content_adjust").exists, "Don’t ask again")
        // Show instructions: the same card above the settings
        for _ in 0..<12 where f != "setup_show:content_adjust" { f = pressButton(app, .down) }
        XCTAssertEqual(f, "setup_show:content_adjust")
        pressButton(app, .select)
        XCTAssertTrue(element(app, "hint:content_adjust").waitForExistence(timeout: 10), "Card from the settings")
        pressButton(app, .menu)
        XCTAssertTrue(element(app, "hint:content_adjust").waitForNonExistence(timeout: 5), "Menu button like Later")
        XCTAssertTrue(state.exists, "back in the settings")
    }

    func testCardBeforeFirstPlaybackAndControlBar() throws {
        let app = try start()
        XCTAssertTrue(element(app, "hint_later").waitForExistence(timeout: 30), "Card at launch")
        Thread.sleep(forTimeInterval: 1)
        pressButton(app, .down)
        pressButton(app, .select)
        XCTAssertTrue(element(app, "continue_watching:tit-2002").waitForExistence(timeout: 20), "Library")
        Thread.sleep(forTimeInterval: 1)
        var f = focus(app)
        print("FOCUS after the card: \(f)")
        // Engine 51: start page, focus on Play in the header (not in the tab bar), Continue Watching below
        XCTAssertTrue(f == "start_play" || f.hasPrefix("continue_watching:"), "Focus back on the start page after Later: \(f)")
        // The order of Continue Watching depends on earlier runs: in the row first to the right, then back
        var movingRight = true
        for _ in 0..<8 where f != "continue_watching:tit-2002" {
            guard f.hasPrefix("continue_watching:") else { f = pressButton(app, .down); continue }
            let before = f
            f = pressButton(app, movingRight ? .right : .left)
            if f == before { movingRight.toggle() }
        }
        XCTAssertEqual(f, "continue_watching:tit-2002")
        pressButton(app, .select)
        let buttonNode = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'continue:' OR identifier BEGINSWITH 'play:'")).firstMatch
        XCTAssertTrue(buttonNode.waitForExistence(timeout: 15), "Detail page")
        Thread.sleep(forTimeInterval: 1)
        pressButton(app, .select)
        XCTAssertTrue(element(app, "hint:content_adjust").waitForExistence(timeout: 10), "Card before the first playback (despite Later at launch)")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(focus(app), "hint_settings")
        pressButton(app, .down)
        pressButton(app, .select)
        // Playback starts; control bar with badge and "Why 60 Hz?"
        XCTAssertTrue(element(app, "display_adjustment").waitForExistence(timeout: 20), "Badge in the control bar")
        XCTAssertTrue(element(app, "why_60hz").exists, "Why 60 Hz? in the control bar")
        print("BADGE \(element(app, "display_adjustment").label)")
    }
}

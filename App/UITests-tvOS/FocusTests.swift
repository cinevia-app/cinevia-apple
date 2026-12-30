import XCTest

/// Focus guidance with the Siri Remote in the tvOS simulator: keys via `XCUIRemote`, focus as identifier
/// (`accessibilityIdentifier`, the same as in `get_view`). Needs a server; address and token come from the
/// test run's environment (xcodebuild passes `TEST_RUNNER_<NAME>` through as `<NAME>`):
///
///     TEST_RUNNER_CINEVIA_SERVER=https://pi:48443 TEST_RUNNER_CINEVIA_TOKEN=… TEST_RUNNER_CINEVIA_PIN=… \
///       xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS -destination 'platform=tvOS Simulator,name=…'
///
/// Without these values the tests are skipped. The first-launch test needs no token, but sends a pairing request
/// to the test server found via Bonjour (same port as CINEVIA_SERVER) (expires there after 5 minutes).
@MainActor
final class FocusTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// Identifier of the focused element ("" if none)
    func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        // List row on tvOS: the cell has the focus, the identifier is on the button inside it
        // The app's identifiers have a colon (title:, episode:, next: …); symbol images carry their name
        // ("checkmark.circle", "film") and count only if nothing else is there
        let inner = e.descendants(matching: .any)
        let own = inner.matching(NSPredicate(format: "identifier CONTAINS ':'")).firstMatch
        if own.exists { return own.identifier }
        let otherwise = inner.matching(NSPredicate(format: "identifier != '' AND NOT identifier CONTAINS '.'")).firstMatch
        return otherwise.exists ? otherwise.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    @discardableResult
    func pressButton(_ app: XCUIApplication, _ key: XCUIRemote.Button, _ n: Int = 1) -> String {
        for _ in 0..<n {
            remote.press(key)
            Thread.sleep(forTimeInterval: 0.6)
        }
        let f = focus(app)
        print("FOCUS after \(Self.name(key)): \(f)")
        return f
    }

    static func name(_ t: XCUIRemote.Button) -> String {
        switch t {
        case .up: "up"
        case .down: "down"
        case .left: "left"
        case .right: "right"
        case .select: "ok"
        case .menu: "menu"
        default: "\(t.rawValue)"
        }
    }

    func withServer(startPage: String = "start") throws -> XCUIApplication {
        let env = ProcessInfo.processInfo.environment
        guard let server = env["CINEVIA_SERVER"], let token = env["CINEVIA_TOKEN"] else {
            throw XCTSkip("CINEVIA_SERVER and CINEVIA_TOKEN missing (TEST_RUNNER_…)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", startPage, "-server", server, "-server-token", token, "-setup-hints", "off"] + (env["CINEVIA_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        return app
    }

    /// Library: Continue Watching, grid, detail page, back to the same tile.
    func testLibraryWithRemote() throws {
        let app = try withServer()
        let title = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title:'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 30), "library with tiles appears (first launch, paired)")
        let next = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'continue_watching:'"))
        let hasContinue = next.firstMatch.waitForExistence(timeout: 10)
        print("FOCUS start: \(focus(app)), continue watching \(next.count)")

        // Initial focus: first tile (Continue Watching or grid)
        Thread.sleep(forTimeInterval: 1.5)
        var f = focus(app)
        print("FOCUS start after loading: \(f)")
        // Home page (Engine 51): focus on Play in the header, below it Continue Watching, Recently Added, Movies
        XCTAssertEqual(f, "start_play", "initial focus on Play in the header")
        for _ in 0..<3 where !(f.hasPrefix("continue_watching:") || f.hasPrefix("title:")) { f = pressButton(app, .down) }
        if hasContinue {
            XCTAssertTrue(f.hasPrefix("continue_watching:"), "first row is Continue Watching: \(f)")
            if next.count > 1 {
                let beside = pressButton(app, .right)
                XCTAssertTrue(beside.hasPrefix("continue_watching:") && beside != f, "right in the row: \(beside)")
            }
            f = pressButton(app, .down)
        }
        for _ in 0..<4 where !(f.hasPrefix("title:") || f.hasPrefix("series:")) { f = pressButton(app, .down) }
        XCTAssertTrue(f.hasPrefix("title:") || f.hasPrefix("series:"), "Movies row: \(f)")
        // The grid mixes movies and series by name (GET /series): both count
        func inGrid(_ k: String) -> Bool { k.hasPrefix("title:") || k.hasPrefix("series:") }
        let a = pressButton(app, .right), b = pressButton(app, .right)
        XCTAssertTrue(inGrid(a) && inGrid(b) && a != f && b != a, "right in the grid: \(f) \(a) \(b)")
        // Below it the Series row (when short: also "All Series" at the end), up again into the Movies row
        let down = pressButton(app, .down)
        XCTAssertTrue((inGrid(down) || down.hasPrefix("start_all_")) && down != b, "next row: \(down)")
        let high = pressButton(app, .up)
        XCTAssertTrue(high.hasPrefix("title:"), "back up into the Movies row: \(high)")

        // Detail page: focus on Continue Watching or Play
        pressButton(app, .select)
        let buttonNode = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'play:' OR identifier BEGINSWITH 'continue:'")).firstMatch
        XCTAssertTrue(buttonNode.waitForExistence(timeout: 20), "detail page with Play")
        Thread.sleep(forTimeInterval: 1)
        let d = focus(app)
        print("FOCUS detail: \(d)")
        XCTAssertTrue(d.hasPrefix("play:") || d.hasPrefix("continue:"), "focus on the detail page: \(d)")
        let tracks = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'track:'")).count
        print("DETAIL texts with tracks: \(tracks)")

        // Menu: back to the library, focus on the tile again
        let back = pressButton(app, .menu)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(focus(app), high, "after Menu back on the tile: \(back)")
    }

    /// Continue Watching leads to the detail page with the focus on "Resume at …".
    func testContinueWatchingMovesFocusOn() throws {
        let app = try withServer()
        let w = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'continue_watching:'")).firstMatch
        guard w.waitForExistence(timeout: 30) else { throw XCTSkip("Server has nothing to continue watching") }
        var f = focus(app)
        for _ in 0..<3 where !f.hasPrefix("continue_watching:") { f = pressButton(app, .down) }
        XCTAssertTrue(f.hasPrefix("continue_watching:"), "\(f)")
        // A tile with progress ("… left" or "S01E01 · at …"); "next: SxxEyy" is an episode without progress.
        // Versions not playable on tvOS (DVD, MPEG-2) have a disabled Continue Watching button that takes no focus;
        // then back and the next tile.
        var checked = false
        for _ in 0..<6 {
            let value = app.buttons[f].value as? String ?? ""
            print("CONTINUE \(f): \(value)")
            // "next: S01E02" (in any language: ends with the episode, without time) is an episode without progress
            if value.range(of: #"S\d+E\d+$"#, options: .regularExpression) != nil { f = pressButton(app, .right); continue }
            pressButton(app, .select)
            let buttonNode = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'continue:'")).firstMatch
            // DVD without converted version (progress was on a conversion deleted since): card instead of button
            let map = app.descendants(matching: .any)["convert"]
            let to = Date().addingTimeInterval(20)
            while !buttonNode.exists, !map.exists, Date() < to { Thread.sleep(forTimeInterval: 0.5) }
            if !buttonNode.exists, map.exists {
                print("CONTINUE \(f): DVD needs converting (card), next tile")
                pressButton(app, .menu)
                Thread.sleep(forTimeInterval: 1)
                f = pressButton(app, .right)
                continue
            }
            XCTAssertTrue(buttonNode.waitForExistence(timeout: 1), "Continue Watching button on the detail page")
            Thread.sleep(forTimeInterval: 1)
            if !buttonNode.isEnabled {
                print("CONTINUE \(f): version not playable here, focus \(focus(app))")
                XCTAssertTrue(focus(app).hasPrefix("play:"), "disabled: focus on the notice button, \(focus(app))")
                pressButton(app, .menu)
                Thread.sleep(forTimeInterval: 1)
                f = pressButton(app, .right)
                continue
            }
            XCTAssertTrue(focus(app).hasPrefix("continue:"), "focus: \(focus(app))")
            checked = true
            break
        }
        XCTAssertTrue(checked, "no playable tile with progress found")
    }

    /// First launch without pairing: find a server (Bonjour) or enter the address, then code field with focus and time left.
    func testFirstLaunchWithoutPairing() throws {
        guard let server = ProcessInfo.processInfo.environment["CINEVIA_SERVER"] else { throw XCTSkip("CINEVIA_SERVER missing") }
        let app = XCUIApplication()
        app.launchArguments = ["-without-server", "-setup-hints", "off"]
        app.launch()
        let address = app.textFields["server_address"]
        XCTAssertTrue(address.waitForExistence(timeout: 15), "first launch shows find server")
        Thread.sleep(forTimeInterval: 1)
        var f = focus(app)
        print("FOCUS first launch: \(f)")
        // Take only the test server's Bonjour hit (same port): there may be other servers on the LAN,
        // such as a development server without TLS that pairing does not work with (docs/offen.md, block 3)
        let port = URL(string: server)?.port.map { ":\($0)" } ?? ":48443"
        _ = app.buttons["found:0"].waitForExistence(timeout: 8)
        let hit = (0..<6).first { app.buttons["found:\($0)"].exists && app.buttons["found:\($0)"].label.contains(port) }
        print("BONJOUR " + (0..<6).compactMap { i in app.buttons["found:\(i)"].exists ? app.buttons["found:\(i)"].label : nil }.joined(separator: " | "))
        if let t = hit {
            for _ in 0..<6 where f != "found:0" && !f.hasPrefix("found:") { f = pressButton(app, .up) }
            for _ in 0..<6 where f != "found:\(t)" { f = pressButton(app, f < "found:\(t)" ? .down : .up) }
            XCTAssertEqual(f, "found:\(t)")
            pressButton(app, .select)
        } else {
            // No Bonjour (other network): address via the on-screen keyboard
            for _ in 0..<4 where f != "server_address" { f = pressButton(app, .down) }
            XCTAssertEqual(f, "server_address")
            pressButton(app, .select)
            app.typeText(server)
            pressButton(app, .menu)
            Thread.sleep(forTimeInterval: 0.8)
            print("ADDRESS: \(address.value ?? "-")")
            f = pressButton(app, .down)
            XCTAssertEqual(f, "connect")
            pressButton(app, .select)
        }
        let code = app.textFields["code"]
        XCTAssertTrue(code.waitForExistence(timeout: 20), "code field after connecting")
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(focus(app), "code", "focus jumps to the code field")
        let rest = app.staticTexts["code_rest"]
        XCTAssertTrue(rest.waitForExistence(timeout: 3), "time left below the boxes")
        print("PAIRING \(rest.label)")
        // Engine 56: device name and server page as QR code (tvOS has no browser)
        let name = app.descendants(matching: .any).matching(identifier: "pairing_device_name").firstMatch
        XCTAssertTrue(name.exists, "device name under which the server shows the code")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "server_page_open_qr").firstMatch.exists,
                      "server page as QR code")
        print("PAIRING \(name.label)")
    }

    /// Series as one tile, episodes inside with the remote, Menu back to the same episode. First series of the
    /// library (Pi: Akte X, demo server: Die Sternwarte von Oedmark), without fixed identifiers.
    func testSeriesViewWithRemote() throws {
        let app = try withServer()
        let series = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'series:'")).firstMatch
        XCTAssertTrue(series.waitForExistence(timeout: 30), "series as one entry")
        let seriesID = series.identifier
        let single = Set(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title:'")).allElementsBoundByIndex.map(\.identifier))
        Thread.sleep(forTimeInterval: 1.5)
        var f = focus(app)
        // From the initial focus (first tile or Continue Watching) down into the grid, there left or right to the series
        // Engine 51: home page; series are in their own row below the movies
        for _ in 0..<16 where f != seriesID {
            f = pressButton(app, f.hasPrefix("series:") ? (before(app, seriesID, f) ? .right : .left) : .down)
        }
        XCTAssertEqual(f, seriesID)
        pressButton(app, .select)
        let episodeButton = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'episode:'")).firstMatch
        XCTAssertTrue(episodeButton.waitForExistence(timeout: 15), "episodes of the series")
        let episode = String(episodeButton.identifier.dropFirst("episode:".count))
        XCTAssertFalse(single.contains("title:\(episode)"), "episode \(episode) not separately in the library")
        Thread.sleep(forTimeInterval: 1)
        let first = focus(app)
        print("FOCUS series \(seriesID): \(first)")
        XCTAssertTrue(first.hasPrefix("episode:") || first.hasPrefix("next:"), "focus in the series view: \(first)")
        let second = pressButton(app, .down)
        XCTAssertTrue(second.hasPrefix("episode:") && second != first, "next episode: \(second)")
        pressButton(app, .select)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'play:' OR identifier == 'umwandeln'")).firstMatch
            .waitForExistence(timeout: 15), "detail page of the episode")
        pressButton(app, .menu)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(focus(app), second, "Menu back to the episode")
    }

    /// Is `target` in the grid to the right of (or below) the tile `from`? Going by the frames of both buttons.
    func before(_ app: XCUIApplication, _ target: String, _ from: String) -> Bool {
        let a = app.buttons[from].frame, b = app.buttons[target].frame
        return b.minY > a.maxY - 1 || (abs(b.minY - a.minY) < a.height / 2 && b.minX > a.minX)
    }

    /// Identification on the detail page: search with the keyboard, scroll to the status (tit-30 is confirmed in the iOS run).
    /// First movie of a status from the server (Pi: tit-30 confirmed, tit-7 suggestion; demo server: tit-2001, tit-2006)
    func movie(_ status: String) throws -> (id: String, title: String) {
        guard let d = ServerData.fromEnvironment else { throw XCTSkip("CINEVIA_SERVER and CINEVIA_TOKEN missing (TEST_RUNNER_…)") }
        guard let f = d.movie(status: status) else { throw XCTSkip("Server without a movie with status \(status)") }
        return f
    }

    /// Movie of the review list with the most candidates (GET /review; Pi: tit-207 with 5, demo server: tit-2006 with 2)
    func findTestMovie() throws -> (id: String, title: String) {
        guard let d = ServerData.fromEnvironment else { throw XCTSkip("CINEVIA_SERVER and CINEVIA_TOKEN missing (TEST_RUNNER_…)") }
        let movies = d.items("/review?limit=500").compactMap { e -> (String, String, Int)? in
            guard let t = e["title"] as? [String: Any], t["kind"] as? String == "film", let id = t["id"] as? String,
                  let name = t["title"] as? String else { return nil }
            return (id, name, (e["candidates"] as? [Any])?.count ?? 0)
        }
        guard let f = movies.max(by: { $0.2 < $1.2 }), f.2 >= 2 else { throw XCTSkip("Review list without a movie with two candidates") }
        return (f.0, f.1)
    }

    /// Library: search field at the top, enter text, then with "down" over the genre bar and filters into the tiles and
    /// left/right to the title; OK opens the detail page
    func searchAndOpen(_ app: XCUIApplication, _ text: String, _ id: String) {
        // Engine 51: search field only in the Search tab (launch with -app.startseite suche)
        XCTAssertTrue(element(app, "search").waitForExistence(timeout: 30), "Search tab")
        Thread.sleep(forTimeInterval: 1.5)
        var f = focus(app)
        // The search field is above the bar (server, years, genres), above it the tabs: up to search field or tabs
        for _ in 0..<6 where f != "search" && !f.hasPrefix("(9 ") { f = pressButton(app, .up) }
        if f.hasPrefix("(9 ") { f = pressButton(app, .down) }
        XCTAssertEqual(f, "search", "search field at the top reachable")
        pressButton(app, .select)
        app.typeText(text)
        pressButton(app, .menu)
        XCTAssertTrue(app.buttons["title:\(id)"].waitForExistence(timeout: 10), "hit \(id)")
        // The genre bar (GET /genres) is between search field and tiles
        f = pressButton(app, .down)
        for _ in 0..<6 where !f.hasPrefix("title:") && !f.hasPrefix("series:") { f = pressButton(app, .down) }
        for _ in 0..<3 where f != "title:\(id)" { f = pressButton(app, .left) }
        for _ in 0..<6 where f != "title:\(id)" { f = pressButton(app, .right) }
        XCTAssertEqual(f, "title:\(id)")
        pressButton(app, .select)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'play:' OR identifier == 'umwandeln'"))
            .firstMatch.waitForExistence(timeout: 15), "detail page")
    }

    func testMatchingVisible() throws {
        let (id, name) = try movie("confirmed")
        let app = try withServer(startPage: "search")
        searchAndOpen(app, name, id)
        let status = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'matching_status:'")).firstMatch
        var n = 0
        while !status.exists, n < 40 { remote.press(.down); Thread.sleep(forTimeInterval: 0.3); n += 1 }
        XCTAssertTrue(status.exists, "identification reached after \(n) steps")
        print("MATCHING tvOS after \(n) steps: \(status.label)")
        XCTAssertTrue(["matching_status:confirmed", "matching_status:suggestion"].contains(status.identifier), status.identifier)
    }

    /// Identification reachable with the remote: movie of the review list with the most candidates (Pi tit-207, demo
    /// tit-2006; other title via CINEVIA_MATCHING_TITLE/_SUCHE), only "down" to the evidence, the candidates and
    /// "Confirm identification", steps counted; then "up" back to the first evidence. Nothing is triggered (no OK on the buttons).
    func testMatchingWithRemote() throws {
        let env = ProcessInfo.processInfo.environment
        let suggestion = try findTestMovie()
        let title = env["CINEVIA_MATCHING_TITLE"] ?? suggestion.id
        let search = env["CINEVIA_MATCHING_SEARCH"] ?? suggestion.title
        print("MATCHING title \(title) (\(search))")
        let app = try withServer(startPage: "search")
        searchAndOpen(app, search, title)
        // The review list loads in the background (860 entries on the Pi); count only once candidates are there
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'candidate:'")).firstMatch
            .waitForExistence(timeout: 30), "candidates loaded")
        Thread.sleep(forTimeInterval: 1)
        var method: [String] = [focus(app)]
        var reached: [String: Int] = [:]
        var equal = 0
        for n in 1...200 { // movies with several versions and many tracks (Pi: Alien: Covenant, over 100 rows)
            remote.press(.down)
            Thread.sleep(forTimeInterval: 0.5)
            let now = focus(app)
            equal = now == method.last ? equal + 1 : 0
            method.append(now)
            for p in ["evidence:", "candidate:", "matching_confirm"] where now.hasPrefix(p) && reached[p] == nil { reached[p] = n }
            if now == "matching_confirm" || equal >= 3 { break }
        }
        print("MATCHING path down: \(method.joined(separator: " > "))")
        print("MATCHING steps: evidence \(reached["evidence:"] ?? -1), candidate \(reached["candidate:"] ?? -1), confirm \(reached["matching_confirm"] ?? -1)")
        XCTAssertNotNil(reached["evidence:"], "evidence reachable with the remote")
        XCTAssertNotNil(reached["candidate:"], "candidates reachable")
        XCTAssertNotNil(reached["matching_confirm"], "confirm reachable")
        // The candidate marked as current is disabled and is skipped
        let candidates = Set(method.filter { $0.hasPrefix("candidate:") })
        print("MATCHING candidates in focus: \(candidates.sorted())")
        // back up to the first evidence
        var high = 0
        var f = focus(app)
        while f != "evidence:0", high < 60 { remote.press(.up); Thread.sleep(forTimeInterval: 0.5); f = focus(app); high += 1 }
        print("MATCHING back to beleg:0 in \(high) steps")
        XCTAssertEqual(f, "evidence:0")
    }

    /// Accessibility audit as on iOS (App/UITests-iOS/AccessibilityTests.swift): library and detail page,
    /// findings as "AUDIT …" lines; does not fail (tvOS mainly reports focus and contrast issues, see
    /// docs/accessibility.md).
    func testAudit() throws {
        let app = try withServer()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title:'")).firstMatch.waitForExistence(timeout: 30))
        func check(_ display: String) throws {
            Thread.sleep(forTimeInterval: 1.5)
            var n = 0
            try app.performAccessibilityAudit { issue in
                n += 1
                print("AUDIT \(display) | \(issue.auditType.rawValue) | \(issue.element?.identifier ?? "-") | \(issue.element?.label ?? "") | \(issue.compactDescription)")
                return true
            }
            print("AUDIT \(display): \(n) findings")
        }
        try check("library")
        pressButton(app, .select)
        _ = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'play:' OR identifier BEGINSWITH 'continue:' OR identifier BEGINSWITH 'episode:'")).firstMatch
            .waitForExistence(timeout: 20)
        try check("detail")
    }

    // MARK: Focus findings from run AQ (task Engine 50, docs/offen.md 2a (4))

    static let controlPort = 47861

    /// The app's control API in the test run (token "t"): status and JSON
    @discardableResult
    func control(_ path: String, _ body: String? = nil) -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(Self.controlPort)/api/v2" + path)!, timeoutInterval: 20)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        if let body { r.httpMethod = "POST"; r.httpBody = Data(body.utf8); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        var data: Data?, status = 0
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { d, a, _ in data = d; status = (a as? HTTPURLResponse)?.statusCode ?? 0; done.fulfill() }.resume()
        wait(for: [done], timeout: 25)
        return (status, data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
    }

    func withDemoAndControl() throws -> XCUIApplication {
        guard let demo = ProcessInfo.processInfo.environment["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "start", "-server", demo, "-server-token", "demo", "-setup-hints", "off",
                               "-control-port", String(Self.controlPort), "-control-token", "t"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title:'")).firstMatch.waitForExistence(timeout: 30))
        return app
    }

    /// fokus_bewegen on the selection screen: below the address there is only the disabled Play button, so no
    /// target (previously the order guessed the toolbar's Settings button, and the focus jumped back to
    /// library). The real up key reaches Settings.
    func testFocusMoveSelection() throws {
        let app = try withDemoAndControl()
        XCTAssertEqual(control("/view", #"{"screen":"selection"}"#).0, 200)
        Thread.sleep(forTimeInterval: 1.5)
        var f = focus(app)
        for _ in 0..<4 where f != "library" { f = pressButton(app, .up) }
        let r1 = control("/view/focus", #"{"direction":"down"}"#).1
        XCTAssertEqual(r1["focus"] as? String, "address", "\(r1)")
        let r2 = control("/view/focus", #"{"direction":"down"}"#).1
        print("FOCUS_MOVE selection down: \(r2)")
        XCTAssertEqual(r2["focus"] as? String, "address", "stays on the address: \(r2)")
        XCTAssertEqual(r2["moved"] as? Bool, false)
        XCTAssertFalse((r2["hint"] as? String ?? "").contains("settings"), "\(r2)")
        let e = control("/view").1["elements"] as? [[String: Any]] ?? []
        XCTAssertEqual(e.first?["id"] as? String, "settings", "toolbar first")
        // Real key: from the library up into the toolbar
        f = pressButton(app, .up)
        f = f == "library" ? pressButton(app, .up) : f
        f = f == "library" ? pressButton(app, .up) : f
        print("FOCUS selection after up: \(f)")
        XCTAssertTrue(f == "settings" || f.hasPrefix("(9 "), "Settings with the key: \(f)")
    }

    /// Detail page (tit-2002, chapters and heart): with the real key all the way down and back up to the heart
    /// (run AQ: "up from Continue to Watchlist not accepted, even with the real key").
    func testDetailPageDownAndUp() throws {
        let app = try withDemoAndControl()
        XCTAssertEqual(control("/link", #"{"url":"cinevia://title/tit-2002"}"#).0, 200)
        XCTAssertTrue(element(app, "remember").waitForExistence(timeout: 15), "detail page with heart")
        Thread.sleep(forTimeInterval: 1.5)
        var method = [focus(app)]
        for _ in 0..<12 {
            let f = pressButton(app, .down)
            if f == method.last { break }
            method.append(f)
        }
        print("DETAIL down: \(method.joined(separator: " > "))")
        let buttons0 = { (k: String) in k.hasPrefix("continue:") || k.hasPrefix("play:") || k == "chapter_show" || k == "remember" }
        var high = [method.last ?? ""]
        for _ in 0..<16 {
            let f = pressButton(app, .up)
            if f == high.last { break }
            high.append(f)
            if buttons0(f) { break }
        }
        // New detail page (Engine 51): the heart is on the right in the row of buttons
        let buttonList = { (k: String) in k.hasPrefix("continue:") || k.hasPrefix("play:") || k == "chapter_show" || k == "remember" }
        XCTAssertTrue(buttonList(high.last ?? ""), "with the key up to the buttons: \(high)")
        for _ in 0..<4 where high.last != "remember" { high.append(pressButton(app, .right)) }
        print("DETAIL up: \(high.joined(separator: " > "))")
        XCTAssertEqual(high.last, "remember", "with the key up to the heart")
        // fokus_bewegen from below: after the neighbors in the window it tries the order, never `back`
        _ = pressButton(app, .down, 3)
        let r = control("/view/focus", #"{"direction":"down"}"#).1
        print("FOCUS_MOVE detail down: \(r)")
        XCTAssertFalse((r["hint"] as? String ?? "").contains("back"), "\(r)")
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }
}

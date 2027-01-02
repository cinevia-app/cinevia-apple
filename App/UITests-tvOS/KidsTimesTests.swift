import XCTest

/// Time rules of a child against a real server: a series with short episodes, a film up to age 6 of the same length and one of
/// 25 minutes with chapters ("Lang…"). Uses the child "Mia" and the parent PIN 4711 of `KidsTests`, creates both if missing.
///
///     TEST_RUNNER_CINEVIA_SERVER=http://… TEST_RUNNER_CINEVIA_TOKEN=… xcodebuild test … -only-testing:Cinevia-tvOS-UITests/KidsTimesTests
@MainActor
final class KidsTimesTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private let pin = "4711"
    private let port = 47905

    override func setUp() async throws {
        continueAfterFailure = false
        guard env["CINEVIA_SERVER"] != nil, env["CINEVIA_TOKEN"] != nil else { throw XCTSkip("CINEVIA_SERVER, CINEVIA_TOKEN missing") }
        // The mock server of scripts/ui-environment.sh knows no kids area
        if try request(env["CINEVIA_SERVER"]!, env["CINEVIA_TOKEN"]!, "GET", "kids", nil).0 == 404 { throw XCTSkip("needs a server with time rules") }
    }

    private func press(_ b: XCUIRemote.Button) { XCUIRemote.shared.press(b); Thread.sleep(forTimeInterval: 0.7) }

    private func element(_ a: XCUIApplication, _ id: String) -> XCUIElement { a.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func focus(_ a: XCUIApplication) -> String {
        let e = a.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.label))"
    }

    private func go(_ a: XCUIApplication, _ id: String, _ b: XCUIRemote.Button = .down) {
        var way: [String] = []
        for _ in 0..<20 {
            let f = focus(a)
            if f == id { return }
            way.append(f)
            press(b)
        }
        picture(a, "lost-\(id)")
        XCTFail("no focus on \(id): \(way)")
    }

    private func picture(_ a: XCUIApplication, _ name: String) {
        let p = XCTAttachment(screenshot: a.screenshot())
        p.name = name
        p.lifetime = .keepAlways
        add(p)
    }

    private func request(_ base: String, _ token: String, _ method: String, _ path: String, _ body: [String: Any]?) throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: "\(base)/api/v2/\(path)")!, timeoutInterval: 60)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let done = expectation(description: path)
        var result: (Int, [String: Any]) = (0, [:])
        URLSession.shared.dataTask(with: r) { d, a, _ in
            result = ((a as? HTTPURLResponse)?.statusCode ?? 0, d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 65)
        return result
    }

    @discardableResult
    private func server(_ method: String, _ path: String, _ body: [String: Any]? = nil) throws -> [String: Any] {
        let a = try request(env["CINEVIA_SERVER"]!, env["CINEVIA_TOKEN"]!, method, path, body)
        XCTAssertTrue((200..<300).contains(a.0), "\(method) \(path): \(a)")
        return a.1
    }

    private func app(_ path: String, _ body: [String: Any]) throws -> (Int, [String: Any]) {
        try request("http://127.0.0.1:\(port)", "t", "POST", path, body)
    }

    /// Child, PIN and rules; the token is unlocked and back in the adult profile
    private func child(_ times: [String: Any]) throws -> String {
        if try server("GET", "kids")["enabled"] as? Bool != true { try server("PATCH", "kids", ["pin": pin]) }
        try server("POST", "kids/unlock", ["pin": pin])
        let list = try XCTUnwrap(server("GET", "profiles")["items"] as? [[String: Any]])
        let id = try list.first { $0["child"] as? Bool == true }?["id"] as? String ?? XCTUnwrap(server("POST", "kids/profiles", ["name": "Mia", "age": 6])["id"] as? String)
        try server("PATCH", "me", ["profile_id": try XCTUnwrap(list.first { $0["standard"] as? Bool == true }?["id"])])
        try server("PATCH", "kids/profiles/\(id)", ["times": times])
        return id
    }

    private func times(_ unit: String, pieces: Int = 1, minutes: Int = 30, from: String = "00:00", to: String = "24:00", enabled: Bool = true) -> [String: Any] {
        let d: [String: Any] = ["pieces": pieces, "minutes": minutes, "from": from, "to": to]
        return ["enabled": enabled, "unit": unit, "school_day": d, "weekend": d, "time_zone": TimeZone.current.identifier]
    }

    /// Movies up to age 6 (short, long) and the episodes
    private func titles() throws -> (episodes: [String], short: String, long: String) {
        let items = try XCTUnwrap(server("GET", "titles?limit=50&fsk=6")["items"] as? [[String: Any]])
        let episodes = items.filter { $0["series"] is [String: Any] }
            .sorted { (($0["series"] as? [String: Any])?["episode"] as? Int ?? 0) < (($1["series"] as? [String: Any])?["episode"] as? Int ?? 0) }
        let movies = items.filter { !($0["series"] is [String: Any]) }
        func movie(_ long: Bool) -> String? { movies.first { ($0["title"] as? String)?.hasPrefix("Lang") == long }?["id"] as? String }
        return (episodes.compactMap { $0["id"] as? String }, try XCTUnwrap(movie(false)), try XCTUnwrap(movie(true)))
    }

    private func start(_ more: [String] = []) -> XCUIApplication {
        let a = XCUIApplication()
        a.launchArguments = ["-server", env["CINEVIA_SERVER"]!, "-server-token", env["CINEVIA_TOKEN"]!, "-setup-hints", "off", "-restore", "off",
                             "-control-port", String(port), "-control-token", "t", "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"] + more
        a.launch()
        Thread.sleep(forTimeInterval: 8)
        // The start page is the first tab
        for _ in 0..<3 { press(.up) }
        for _ in 0..<6 { press(.left) }
        press(.down)
        return a
    }

    private func typePin(_ a: XCUIApplication, _ field: String, _ ok: String) {
        go(a, field)
        press(.select)
        a.typeText(pin)
        press(.menu)
        Thread.sleep(forTimeInterval: 0.8)
        go(a, ok)
        press(.select)
        Thread.sleep(forTimeInterval: 2)
    }

    private func settingsTab() {
        for _ in 0..<5 { press(.up) }
        for _ in 0..<8 { press(.right) }
    }

    /// Settings: switch the rules on, look at a day; then the child before the hours, the parents allow one more
    func testRulesAndParents() throws {
        let now = Calendar.current.component(.hour, from: Date())
        try XCTSkipIf(now >= 22, "needs hours that begin later today")
        let id = try child(times("pieces", from: "22:00", to: "24:00", enabled: false))
        let t = try titles()
        var a = start()
        settingsTab()
        go(a, "settings_open"); press(.select); Thread.sleep(forTimeInterval: 1)
        go(a, "kids_open"); press(.select)
        if element(a, "kids_pin").waitForExistence(timeout: 3) { typePin(a, "kids_pin", "kids_pin_ok") }
        go(a, "kids_child:\(id)"); press(.select); Thread.sleep(forTimeInterval: 1)
        picture(a, "1-child")
        go(a, "kids_times"); press(.select); Thread.sleep(forTimeInterval: 1)
        go(a, "kids_times_on"); press(.select)
        XCTAssertTrue(element(a, "kids_school_days").waitForExistence(timeout: 8), "rules on")
        Thread.sleep(forTimeInterval: 2)
        picture(a, "2-times")
        go(a, "kids_school_days"); press(.select); Thread.sleep(forTimeInterval: 1)
        picture(a, "3-day")
        a.terminate()

        try server("PATCH", "me", ["profile_id": id])
        a = start()
        picture(a, "4-before-hours")
        XCTAssertTrue(element(a, "kids_today").waitForExistence(timeout: 10), "the line on the start page")
        _ = try app("playback", ["title_id": t.episodes[0]])
        XCTAssertTrue(element(a, "kids_over").waitForExistence(timeout: 10), "refused with a friendly screen")
        Thread.sleep(forTimeInterval: 1)
        picture(a, "5-not-yet")
        go(a, "kids_parents", .right); press(.select); Thread.sleep(forTimeInterval: 1)
        typePin(a, "kids_pin", "kids_pin_ok")
        XCTAssertTrue(element(a, "kids_more").waitForExistence(timeout: 8))
        picture(a, "6-parents")
        go(a, "kids_more"); press(.select); Thread.sleep(forTimeInterval: 2)
        picture(a, "7-more")
        go(a, "kids_back"); press(.select)
        Thread.sleep(forTimeInterval: 8)
        picture(a, "8-goes-on")
        XCTAssertEqual(try app("commands", ["command": "stop"]).0 / 100, 2, "the episode started by itself")
        Thread.sleep(forTimeInterval: 2)
        picture(a, "9-child-start")
    }

    /// One episode a day: a film is too much, the episode runs to its end, then it is over
    func testGoodbyeAfterTheEpisode() throws {
        let id = try child(times("pieces"))
        let t = try titles()
        try server("PATCH", "me", ["profile_id": id])
        let a = start()
        picture(a, "1-start")
        _ = try app("playback", ["title_id": t.short])
        XCTAssertTrue(element(a, "kids_over").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        picture(a, "2-film-too-much")
        go(a, "kids_ok", .left); press(.select); Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(try app("playback", ["title_id": t.episodes[0]]).0 / 100, 2)
        XCTAssertTrue(element(a, "kids_over").waitForExistence(timeout: 230), "goodbye after the end")
        Thread.sleep(forTimeInterval: 1)
        picture(a, "3-goodbye")
        XCTAssertEqual(try server("GET", "kids/today")["reason"] as? String, "amount")
        go(a, "kids_ok", .left); press(.select); Thread.sleep(forTimeInterval: 1)
        picture(a, "4-start-after")
    }

    /// Five minutes: the long film is asked about, runs over the limit to the end of a chapter and stops there
    func testNaturalEndAtTheChapter() throws {
        let id = try child(times("minutes", minutes: 5))
        let t = try titles()
        try server("PATCH", "me", ["profile_id": id])
        let a = start()
        picture(a, "1-start")
        _ = try app("playback", ["title_id": t.long])
        XCTAssertTrue(element(a, "kids_too_long").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        picture(a, "2-too-long")
        go(a, "kids_anyway", .right); press(.select)
        XCTAssertTrue(element(a, "kids_ends_soon").waitForExistence(timeout: 345), "announced")
        picture(a, "3-ends-soon")
        XCTAssertTrue(element(a, "kids_over").waitForExistence(timeout: 100), "stopped")
        Thread.sleep(forTimeInterval: 1)
        picture(a, "4-goodbye")
        // The last report may still be on its way
        var p = 0.0
        for _ in 0..<10 {
            p = try XCTUnwrap(server("GET", "progress/\(t.long)")["position"] as? Double)
            if abs(p - (p / 80).rounded() * 80) < 4 { break }
            Thread.sleep(forTimeInterval: 1)
        }
        print("USUAL stopped at \(p)")
        // Chapters of the test film begin every 80 seconds
        XCTAssertLessThan(abs(p - (p / 80).rounded() * 80), 4, "at the end of a chapter: \(p)")
    }

    /// Hours without use: an adult profile asks for the parent PIN
    func testPinAfterHoursWithoutUse() throws {
        _ = try child(times("pieces", enabled: false))
        let a = start(["-profile-picker", "on", "-kids-idle"])
        XCTAssertTrue(element(a, "profile_picker").waitForExistence(timeout: 10))
        press(.menu)
        XCTAssertTrue(element(a, "profile_picker").exists, "Menu does not lead past the PIN")
        for _ in 0..<3 { press(.left) }
        press(.select)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(element(a, "profile_pin").exists, "PIN for the adult profile")
        picture(a, "1-idle-pin")
        press(.select)
        a.typeText(pin)
        press(.menu)
        go(a, "profile_pin_ok"); press(.select)
        XCTAssertTrue(element(a, "profile_picker").waitForNonExistence(timeout: 10), "open again")
        picture(a, "2-open")
    }

    /// The setting "PIN at Every Start"
    func testPinAtEveryStart() throws {
        _ = try child(times("pieces", enabled: false))
        let a = start(["-profile-picker", "on", "-app.kids.pin_at_start", "YES"])
        XCTAssertTrue(element(a, "profile_picker").waitForExistence(timeout: 10))
        press(.menu)
        XCTAssertTrue(element(a, "profile_picker").exists, "Menu does not lead past the PIN")
    }

    /// "For Kids" on the page of a show
    func testReleaseOnAShow() throws {
        _ = try child(times("pieces", enabled: false))
        let a = start()
        let shows = try XCTUnwrap(server("GET", "series?limit=5")["items"] as? [[String: Any]])
        _ = try app("link", ["url": "cinevia://series/\(try XCTUnwrap(shows.first?["id"] as? String))"])
        XCTAssertTrue(element(a, "kids_release").waitForExistence(timeout: 15), "button on the page of the show")
        Thread.sleep(forTimeInterval: 2)
        picture(a, "1-show")
        go(a, "kids_release")
        press(.select)
        Thread.sleep(forTimeInterval: 1)
        if element(a, "kids_pin").exists { typePin(a, "kids_pin", "kids_pin_ok") }
        let c = a.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'kids_visible:'")).firstMatch
        XCTAssertTrue(c.waitForExistence(timeout: 8))
        picture(a, "2-sheet")
    }
}

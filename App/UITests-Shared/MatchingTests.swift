import XCTest

/// Check and correct the identification (task Engine 32, item 2): a customer's path with a wrong match on the
/// demo server (changes it there, so only with `CINEVIA_DEMO` equal to `CINEVIA_SERVER`; never against the Pi).
///
/// - `testCandidateUndoConfirm` (tit-2006): origin and candidates with year and match, choose another
///   candidate, undo, confirm. tvOS: after every action the focus is on the next sensible button (undo or change),
///   not just anywhere.
/// - `testCandidatesWithImageYearAndReasons` (tit-2006, Engine 34): set to open on the server; the notice at the top
///   names the best candidate with year and best reason and leads to the list (tvOS: focus on the first candidate). The
///   list shows image (via the server, `<demo>/candidates/tmdb-99000006.png`), year, original title, source, reasons;
///   the second candidate has no image (placeholder). VoiceOver reads year and reason.
/// - `testChangeToEpisode` (tit-2008): "Change …" form, first a wrong year (error in the form, it stays open),
///   then episode of a series with series, season, episode; notice about the sync, undo is there.
/// - `testOtherDevice` (tit-2003): another device sets the identification to open on the server
///   (`match.changed`): the open page shows it without restart, "Check identification" appears at the top and
///   leads to the identification.
///
/// The test navigates to the detail page via the control API (the path through the library is in other tests); in the
/// identification section the test operates like a person: iOS taps, tvOS presses the remote, macOS clicks and types
/// (Return sends, Esc cancels).
///
///     TEST_RUNNER_CINEVIA_SERVER=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_TOKEN=demo \
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test … -only-testing:<target>/MatchingTests
@MainActor
final class MatchingTests: XCTestCase {
    let port = 47_908
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 30)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var last = ""
        for _ in 0..<20 {
            do {
                let (d, _) = try await URLSession.shared.data(for: r)
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                last = "\(error)"
                try await Task.sleep(for: .seconds(1))
            }
        }
        XCTFail("Control API not reachable: \(last)")
        return [:]
    }

    /// Like another device: PUT /titles/{id}/identity directly on the demo server
    func onServer(_ data: ServerData, _ title: String, _ fields: [String: Any]) async throws -> Int {
        var r = URLRequest(url: URL(string: data.server + "/api/v2/titles/\(title)/identity")!, timeoutInterval: 15)
        r.httpMethod = "PUT"
        r.setValue("Bearer \(data.token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: fields)
        let (_, a) = try await URLSession.shared.data(for: r)
        return (a as? HTTPURLResponse)?.statusCode ?? 0
    }

    /// Tiles according to the control API (`get_view`): on tvOS the grid below Continue Watching and Watchlist is
    /// often off screen, where XCUITest has no tile yet
    func tilesAppear(seconds: Int = 40) async throws -> Bool {
        for _ in 0..<seconds {
            if let a = try? await control("GET", "/view"),
               (a["elements"] as? [[String: Any]] ?? []).contains(where: { e in
                   (e["id"] as? String).map { $0.hasPrefix("title:") || $0.hasPrefix("series:") } ?? false }) { return true }
            try await Task.sleep(for: .seconds(1))
        }
        return false
    }

    func start() async throws -> (XCUIApplication, ServerData) {
        guard let data = ServerData.fromEnvironment else { throw XCTSkip("CINEVIA_SERVER and CINEVIA_TOKEN missing (TEST_RUNNER_…)") }
        guard ServerData.isAgainstDemo else { throw XCTSkip("Writes to the server: only against the demo server (CINEVIA_DEMO)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", data.server, "-server-token", data.token, "-server-rights", "lesen,play,control,pflegen",
                               "-setup-hints", "off", "-control-port", String(port), "-control-token", token]
        app.launch()
        let tiles = try await tilesAppear()
        XCTAssertTrue(tiles, "Library with tiles")
        return (app, data)
    }

    /// Open the detail page and wait until the identification with permissions is there
    func openItem(_ app: XCUIApplication, _ title: String) async throws {
        try await control("POST", "/view", ["screen": "library"])
        try await control("POST", "/view", ["title_id": title])
        for _ in 0..<30 {
            let a = try await control("GET", "/view")
            let ids = (a["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            if ids.contains("matching_change") { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("Identification with pflegen permission on \(title)")
    }

    func ids(_ a: [String: Any]) -> [String] { (a["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String } }

    /// State via the control API (get_view): list rows off screen do not exist for XCUITest
    func isShown(_ id: String, _ present: Bool = true, seconds: Int = 15) async throws -> Bool {
        for _ in 0..<(seconds * 2) {
            if ids(try await control("GET", "/view")).contains(id) == present { return true }
            try await Task.sleep(for: .milliseconds(500))
        }
        return false
    }

    /// State of the identification for debugging: focus according to the control API and the system, the
    /// identification's elements with `active` and details
    func situation(_ app: XCUIApplication) async throws -> String {
        let a = try await control("GET", "/view")
        let e = (a["elements"] as? [[String: Any]] ?? []).filter { ($0["id"] as? String)?.hasPrefix("match") ?? false }
            .map { "\($0["id"] ?? "-") enabled=\($0["enabled"] ?? "-") \"\($0["text"] ?? "")\" \($0["details"] ?? "")" }
        #if os(tvOS)
        let system = focus(app)
        #else
        let system = "-"
        #endif
        // Where the rows are (points): a row off screen does not exist for the system
        let frame = ["candidate:0", "candidate:1", "matching_confirm", "matching_change", "matching_undo"].map { id -> String in
            let x = element(app, id)
            return x.exists ? "\(id) y \(Int(x.frame.minY))…\(Int(x.frame.maxY))" : "\(id) missing"
        }.joined(separator: ", ")
        return "frames \(frame) | focus \(a["focus"] ?? "-") system \(system) hint \(a["hint"] ?? "-") | " + e.joined(separator: " | ")
    }

    func text(_ id: String) async throws -> String {
        let a = try await control("GET", "/view")
        return (a["elements"] as? [[String: Any]] ?? []).first { $0["id"] as? String == id }?["text"] as? String ?? ""
    }

    // MARK: Operating per platform

    #if os(tvOS)
    let remote = XCUIRemote.shared

    /// Identifier of the focused element (like FokusTests)
    func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let inner = e.descendants(matching: .any)
        let own = inner.matching(NSPredicate(format: "identifier CONTAINS ':' OR identifier BEGINSWITH 'matching'")).firstMatch
        if own.exists { return own.identifier }
        let otherwise = inner.matching(NSPredicate(format: "identifier != '' AND NOT identifier CONTAINS '.'")).firstMatch
        return otherwise.exists ? otherwise.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    /// With "down" (or "up") to the element, at most `max` steps; at the edge (focus no longer moves) the search turns
    /// around once. Returns the number of steps
    @discardableResult
    func setFocus(_ app: XCUIApplication, _ id: String, max: Int = 40, high: Bool = false) -> Int {
        var direction = high
        var reversed = false
        var before = ""
        for n in 0...max {
            let now = focus(app)
            // Segments of a picker have no identifier of their own: focus inside the target counts too
            let inner = element(app, id).descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
            if now == id || (element(app, id).exists && inner.exists) { print("MATCHING focus \(id) after \(n) steps"); return n }
            if n > 0, now == before, !reversed { direction.toggle(); reversed = true }
            before = now
            remote.press(direction ? .up : .down)
            Thread.sleep(forTimeInterval: 0.5)
        }
        XCTFail("Focus does not reach \(id) (is on \(focus(app)))")
        return -1
    }

    func operate(_ app: XCUIApplication, _ id: String) {
        setFocus(app, id)
        remote.press(.select)
    }

    /// Waits for focus on an element (after an action the app sets it itself)
    func waitForFocus(_ app: XCUIApplication, _ id: String, seconds: Double = 8) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if focus(app) == id { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        print("MATCHING focus is on \(focus(app)), expected \(id)")
        return false
    }
    #else
    /// Scroll to the element (iOS) and tap, or click (macOS)
    func operate(_ app: XCUIApplication, _ id: String) {
        let e = element(app, id)
        #if os(iOS)
        for _ in 0..<8 where !(e.exists && e.isHittable) { app.swipeUp() }
        for _ in 0..<12 where !(e.exists && e.isHittable) { app.swipeDown() }   // target is above
        XCTAssertTrue(e.waitForExistence(timeout: 5) && e.isHittable, "\(id) reachable")
        e.tap()
        #else
        XCTAssertTrue(e.waitForExistence(timeout: 10), "\(id) present")
        e.click()
        #endif
    }
    #endif

    /// Text into a form field (clear it first)
    func enterText(_ app: XCUIApplication, _ id: String, _ text: String) {
        let field = element(app, id)
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Field \(id)")
        #if os(tvOS)
        // Remote: focus the field, click opens the keyboard; typeText does not replace, so clear first
        setFocus(app, id, high: false)
        remote.press(.select)
        Thread.sleep(forTimeInterval: 1)
        let old = (field.value as? String) ?? ""
        if !old.isEmpty { app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        if !text.isEmpty { app.typeText(text) }
        remote.press(.menu)  // keyboard closed, back to the form
        Thread.sleep(forTimeInterval: 1)
        #else
        #if os(iOS)
        field.tap()
        #else
        field.click()
        #endif
        let old = (field.value as? String) ?? ""
        if !old.isEmpty, old != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 2))
        }
        if !text.isEmpty { field.typeText(text) }
        #endif
    }

    // MARK: Tests

    func testCandidateUndoConfirm() async throws {
        let (app, data) = try await start()
        // State as in the catalog: MediaLibraryTests confirms tit-2006 in the same suite, a confirmed title has no
        // candidates left on the demo server
        let resetStatus = try await onServer(data, "tit-2006", ["status": "suggestion", "tmdb_id": NSNull(), "locked": false])
        XCTAssertEqual(resetStatus, 200, "tit-2006 on the demo server set to vorschlag")
        try await openItem(app, "tit-2006")
        let a = try await control("GET", "/view")
        XCTAssertTrue(ids(a).contains("matching_origin"), "origin named: \(ids(a))")
        XCTAssertTrue(ids(a).contains("candidate:1"), "two candidates: \(ids(a))")

        // Choose another candidate (the 2009 candidate)
        operate(app, "candidate:1")
        let hasUndo = try await isShown("matching_undo")
        XCTAssertTrue(hasUndo, "undo after the candidate")
        #if os(tvOS)
        let focusArrived = waitForFocus(app, "matching_undo")
        if !focusArrived { print("MATCHING focus not on undo: \(try await situation(app))") }
        XCTAssertTrue(focusArrived, "focus on undo after the candidate")
        #endif
        let status = try await text("match")
        XCTAssertTrue(status.contains("TMDB 99000106"), "candidate on the server: \(status)")

        // Undo
        operate(app, "matching_undo")
        let method = try await isShown("matching_undo", false)
        if !method { print("MATCHING undo still there: \(try await situation(app))") }
        XCTAssertTrue(method, "undo done")
        #if os(tvOS)
        XCTAssertTrue(waitForFocus(app, "matching_change"), "focus on change after undo")
        #endif
        let back = try await text("match")
        XCTAssertFalse(back.contains("99000106"), "identifier reverted: \(back)")

        // Confirm
        #if os(tvOS)
        setFocus(app, "matching_confirm", high: true)
        remote.press(.select)
        #else
        operate(app, "matching_confirm")
        #endif
        let confirmed = try await isShown("matching_confirm", false)
        let after = try await text("match")
        XCTAssertTrue(confirmed && after.lowercased().contains("confirmed"), "confirmed: \(after)")
        #if os(tvOS)
        XCTAssertTrue(waitForFocus(app, "matching_undo"), "focus on undo after confirming")
        #endif
    }

    /// Fields of an element of the view (control API)
    func controlElement(_ id: String) async throws -> [String: Any] {
        let a = try await control("GET", "/view")
        return (a["elements"] as? [[String: Any]] ?? []).first { $0["id"] as? String == id } ?? [:]
    }

    /// Waits until an element's details contain the text
    func details(_ id: String, contained part: String, seconds: Int = 20) async throws -> String {
        var d = ""
        for _ in 0..<(seconds * 2) {
            d = try await controlElement(id)["details"] as? String ?? ""
            if d.contains(part) { return d }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("\(id): \(part) missing in \(d)")
        return d
    }

    func testCandidatesWithImageYearAndReasons() async throws {
        let (app, data) = try await start()
        let open = try await onServer(data, "tit-2006", ["status": "open", "tmdb_id": NSNull(), "locked": false])
        XCTAssertEqual(open, 200, "tit-2006 open on the demo server")
        try await openItem(app, "tit-2006")

        // Notice at the top: doubt and the best candidate with year and best reason (without counter-reason: the first)
        var hint = ""
        for _ in 0..<30 {
            hint = try await text("matching_hint")
            if hint.contains("Kupfergarten (2022)") { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertTrue(hint.contains("Kupfergarten (2022)"), "best candidate in the notice: \(hint)")
        let k0 = try await controlElement("candidate:0")["details"] as? String ?? ""
        let firstReason = k0.components(separatedBy: "grund_text ").dropFirst().first?.components(separatedBy: " | ").first ?? "?"
        XCTAssertTrue(hint.contains(firstReason), "best reason \(firstReason) in the notice: \(hint)")
        let up = element(app, "matching_hint")
        XCTAssertTrue(up.waitForExistence(timeout: 10), "notice on screen")

        // Via the notice to the list: like a customer (remote or tap); the rows appear, the images load
        #if os(tvOS)
        setFocus(app, "matching_hint", high: true)
        remote.press(.select)
        XCTAssertTrue(waitForFocus(app, "candidate:0"), "focus on the first candidate after the notice")
        #else
        operate(app, "matching_hint")
        #endif

        // First candidate: image via the server, year, original title, source, reasons as codes
        let d0 = try await details("candidate:0", contained: "frame present (")
        for part in ["jahr 2022", "originaltitel The Copper Garden", "source tmdb", "/api/v2/titles/tit-2006/candidates/tmdb-99000006/image",
                     "gruende candidate_title_equal,candidate_year_equal,candidate_runtime_matches,candidate_tmdb_id", "94 %"] {
            XCTAssertTrue(d0.contains(part), "candidate:0 \(part): \(d0)")
        }
        // Second: no image on the server (placeholder), counter-reasons
        let d1 = try await controlElement("candidate:1")["details"] as? String ?? ""
        for part in ["frame none", "jahr 2009", "candidate_year_different", "candidate_runtime_different"] {
            XCTAssertTrue(d1.contains(part), "candidate:1 \(part): \(d1)")
        }
        // Messages translated: no code in the text, year filled in
        let reasonText = d1.components(separatedBy: "grund_text ").dropFirst().first ?? ""
        XCTAssertTrue(reasonText.contains("2009") && reasonText.contains("2022") && !reasonText.contains("candidate_"), "reasons: \(reasonText)")

        // VoiceOver: the element on screen reads title, year, original title and the reason
        let line = element(app, "candidate:0")
        XCTAssertTrue(line.waitForExistence(timeout: 10), "candidate on screen")
        let label = line.label
        XCTAssertTrue(label.contains("2022") && label.contains("The Copper Garden") && label.contains(firstReason),
                      "VoiceOver: \(label)")
        let second = element(app, "candidate:1")
        if second.exists { XCTAssertTrue(second.label.contains("2009"), "VoiceOver candidate:1: \(second.label)") }
        // State as in the catalog for later tests
        let back = try await onServer(data, "tit-2006", ["status": "suggestion", "tmdb_id": NSNull(), "locked": false])
        XCTAssertEqual(back, 200)
    }

    func testChangeToEpisode() async throws {
        let (app, _) = try await start()
        try await openItem(app, "tit-2008")
        operate(app, "matching_change")
        XCTAssertTrue(element(app, "matching_field_title").waitForExistence(timeout: 10), "form open")

        // Wrong year: error in the form, it stays open
        enterText(app, "matching_field_year", "20x")
        operate(app, "matching_send")
        XCTAssertTrue(element(app, "matching_error").waitForExistence(timeout: 10), "error for a wrong year")
        XCTAssertTrue(element(app, "matching_field_title").exists, "form stays open")

        // Episode of a series
        enterText(app, "matching_field_year", "")
        enterText(app, "matching_field_title", "Leuchtfeuer")
        #if os(tvOS)
        setFocus(app, "matching_field_kind", high: true)
        remote.press(.right)
        try await Task.sleep(for: .milliseconds(500))
        remote.press(.select)
        #else
        let episode = element(app, "matching_field_kind").buttons.element(boundBy: 1)
        if episode.exists {
            #if os(iOS)
            episode.tap()
            #else
            episode.click()
            #endif
        }
        #endif
        XCTAssertTrue(element(app, "matching_field_series").waitForExistence(timeout: 10), "fields for the episode")
        enterText(app, "matching_field_series", "Hafenamt Lindholm")
        enterText(app, "matching_field_season", "3")
        enterText(app, "matching_field_episode", "1")
        #if os(macOS)
        app.typeKey(.return, modifierFlags: [])
        #else
        operate(app, "matching_send")
        #endif
        for _ in 0..<30 where element(app, "matching_field_title").exists { try await Task.sleep(for: .milliseconds(500)) }
        XCTAssertFalse(element(app, "matching_field_title").exists, "form closed")
        let a = try await control("GET", "/view")
        XCTAssertTrue(ids(a).contains("matching_undo") && ids(a).contains("matching_reconcile"),
                      "undo and notice about the sync: \(ids(a))")
        let z = try await control("GET", "/search?text=Leuchtfeuer&limit=5")
        print("MATCHING search Leuchtfeuer: \(z)")
        XCTAssertTrue("\(z)".contains("tit-2008"), "search finds the episode: \(z)")
    }

    func testOtherDevice() async throws {
        let (app, data) = try await start()
        // State as in the catalog (confirmed), also after an earlier run on the same server; the demo server does not
        // confirm an open title directly, hence via vorschlag; without lock, otherwise 409 when setting to open
        for status in ["suggestion", "confirmed"] {
            let r = try await onServer(data, "tit-2003", ["status": status, "locked": false])
            XCTAssertEqual(r, 200, "tit-2003 on the demo server set to \(status)")
        }
        try await openItem(app, "tit-2003")
        XCTAssertFalse(element(app, "matching_hint").exists, "confirmed: no notice at the top")
        // Another device sets the identification to open; the page is open and does not reload by itself
        let st = try await onServer(data, "tit-2003", ["status": "open"])
        XCTAssertEqual(st, 200, "PUT on the demo server")
        XCTAssertTrue(element(app, "matching_hint").waitForExistence(timeout: 15), "notice at the top without restart (match.changed)")
        let d = try await control("GET", "/diagnostics")
        print("MATCHING follow-up: \(d["match"] ?? "-")")
        XCTAssertGreaterThanOrEqual((d["match"] as? [String: Any])?["events"] as? Int ?? 0, 1, "event arrived")
        #if os(tvOS)
        // The notice is at the top: up to there, click leads to the identification (without candidates: change)
        setFocus(app, "matching_hint", high: true)
        remote.press(.select)
        XCTAssertTrue(waitForFocus(app, "matching_change"), "focus jumps to change")
        #else
        operate(app, "matching_hint")
        let target = element(app, "matching_change")
        for _ in 0..<15 where !(target.exists && target.isHittable) { try await Task.sleep(for: .milliseconds(300)) }
        XCTAssertTrue(target.exists && target.isHittable, "page scrolls to change")
        operate(app, "matching_change")
        XCTAssertTrue(element(app, "matching_field_title").waitForExistence(timeout: 10), "form from the notice")
        #if os(macOS)
        app.typeKey(.escape, modifierFlags: [])
        #else
        operate(app, "matching_cancel")
        #endif
        XCTAssertTrue(element(app, "matching_field_title").waitForNonExistence(timeout: 10), "cancel closes the form")
        #endif
    }
}

import XCTest

/// Settings > Server Status > Sources with touch (task Engine 14, step 4): files of the source (`content`, filter,
/// more) and "Scan now" (scan job followed to the end), as in the web admin. Through the control API no scan starts
/// (409 confirmation_required with preview). Numbers via the control API (list_sources) and the mock.
///
/// - `testRealServer`: against a locally built server 0.2.0 (submodule, "Lakeside (Test)" on 8798, source qu-filme
///   with two movies and their sidecars, token with pflegen/verwalten). The scan rereads the same files, changes nothing.
/// - `testRunningScanAndMore`: against the mock (scripts/image-sources-mock.py): a scan is already running, the app
///   gets 409 and follows it; 51 files in pages of 50, three orphaned sidecars.
///
/// - `testChecksumsRealServer`: against the local server 0.3.0: Scan now with checksums waits outside
///   the night window (notice), cancel (DELETE); without night window SHA-256 in the file list. Sets the night window
///   briefly and turns it off again afterwards; restamps the test movies in CINEVIA_SERVER2_MOVIES (time, not content).
///
/// - `testFindingsAndSourceLocked`: against the mock (server 51709bd): findings of the source (counter, four suggestions,
///   candidate, text in the app's language), `get_source_findings`; adding a source with `/etc/cinevia` gives the
///   message `source_locked`, via the control API 409 confirmation_required.
///
/// Never against the Pi (the real server scans there).
///
///     scripts/demo-server.sh --background
///     scripts/image-sources-mock.py &
///     TEST_RUNNER_CINEVIA_SERVER2=http://127.0.0.1:8798 TEST_RUNNER_CINEVIA_SERVER2_TOKEN=<token> \
///       TEST_RUNNER_CINEVIA_SERVER2_MOVIES=$PWD/build/server2/filme \
///       TEST_RUNNER_CINEVIA_FRAMES=http://127.0.0.1:8792 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-iOS \
///       -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:Cinevia-iOS-UITests/SourcesPageTests
@MainActor
final class SourcesPageTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_895

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func request(_ url: URL, method: String = "GET", body: [String: Any]? = nil, token: String? = "t") throws -> (Int, [String: Any]) {
        var r = URLRequest(url: url, timeoutInterval: 30)
        r.httpMethod = method
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var data: Data?
        var status = 0
        let done = expectation(description: url.path)
        URLSession.shared.dataTask(with: r) { d, a, _ in
            data = d
            status = (a as? HTTPURLResponse)?.statusCode ?? 0
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 35)
        return (status, data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
    }

    func control(_ path: String, _ body: [String: Any]? = nil) throws -> [String: Any] {
        try request(URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, method: body == nil ? "GET" : "POST", body: body).1
    }

    /// Entry of the source from list_sources
    func source(_ id: String) throws -> [String: Any] {
        let l = try control("/server/sources")["items"] as? [[String: Any]] ?? []
        return try XCTUnwrap(l.first { $0["id"] as? String == id }, "Source \(id) in \(l.count) entries")
    }

    func files(_ id: String) throws -> [[String: Any]] {
        (try source(id)["files_list"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
    }

    /// Swipe up until the element is visible and tappable
    func enterText(_ app: XCUIApplication, _ id: String, shouldTap: Bool = true) {
        // The form is a list: rows below the visible area exist only after scrolling
        let e = element(app, id)
        _ = e.waitForExistence(timeout: 5)
        // isHittable already holds when the element is only half inside the window (checksums switch at y 940-992 in a
        // window up to 956, since the findings): the tap would then go past the edge. Only fully inside the window, with
        // a margin to the bars at the bottom and top, counts as visible.
        let window = app.windows.firstMatch.frame
        func visible() -> Bool {
            guard e.exists, e.isHittable else { return false }
            let f = e.frame
            return f.minY >= window.minY + 60 && f.maxY <= window.maxY - 90
        }
        var n = 0
        while !visible(), n < 30, !(e.exists && e.frame.minY < window.minY + 60) { app.swipeUp(velocity: .slow); n += 1 }
        // ... or it is above (after "More" the filter is far up)
        n = 0
        while !visible(), n < 50 { app.swipeDown(velocity: .slow); n += 1 }
        XCTAssertTrue(visible(), "\(id) tappable: \(e.exists ? "\(e.frame)" : "missing") in window \(window)")
        // Let scrolling settle, otherwise the finger hits the neighboring row
        Thread.sleep(forTimeInterval: 0.8)
        if shouldTap { e.tap() }
    }

    /// First row of the file list: it is below "Contents" and appears only when scrolling (the list builds only what is
    /// visible; since the update section "Contents" is often at the bottom edge)
    func firstFile(_ app: XCUIApplication, _ q: String) -> Bool {
        let e = element(app, "file:\(q):1")
        if e.waitForExistence(timeout: 5) { return true }
        for _ in 0..<6 {
            app.swipeUp(velocity: .slow)
            if e.waitForExistence(timeout: 2) { return true }
        }
        return e.waitForExistence(timeout: 5)
    }

    func start(_ server: String, token: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", token, "-control-port", String(port), "-control-token", "t",
                               "-setup-hints", "off"]
        app.launch()
        var display = ""
        for _ in 0..<60 where display != "library" {
            Thread.sleep(forTimeInterval: 0.5)
            display = (try? control("/view"))?["screen"] as? String ?? ""
        }
        XCTAssertEqual(display, "library")
        // Do not swallow a refusal: without the page every row below looks like a scrolling problem
        let answer = try? request(URL(string: "http://127.0.0.1:\(port)/api/v2/view")!, method: "POST", body: ["screen": "server_state"])
        XCTAssertEqual(answer?.0, 200, "Server page: \(answer?.1 ?? [:])")
        XCTAssertEqual(answer?.1["screen"] as? String, "server_state")
        return app
    }

    func waitFor(_ seconds: Double, _ condition: () throws -> Bool) rethrows -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if try condition() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return try condition()
    }

    func testRealServer() throws {
        guard let s2 = env["CINEVIA_SERVER2"], let tok = env["CINEVIA_SERVER2_TOKEN"] else {
            throw XCTSkip("CINEVIA_SERVER2/CINEVIA_SERVER2_TOKEN missing (local server 0.2.0)")
        }
        let q = "src-movies"
        let app = start(s2, token: tok)

        // Show files: two movies, two sidecars, all matched
        enterText(app, "source_content:\(q)")
        XCTAssertTrue(firstFile(app, q), "first file")
        var d = try files(q)
        XCTAssertEqual(d.count, 4, "\(d)")
        XCTAssertEqual(d.filter { $0["media_kind"] as? String == "video" }.count, 2)
        XCTAssertTrue(d.filter { $0["media_kind"] as? String == "video" }.allSatisfy { $0["sidecar"] as? String == "present" && $0["warning"] as? Bool == false })
        XCTAssertFalse(element(app, "source_more:\(q)").exists, "one page")

        // Filter: without sidecar -> none
        enterText(app, "source_filter:\(q)")
        XCTAssertTrue(element(app, "content_empty:\(q)").waitForExistence(timeout: 15), "no files without sidecar")
        let list = try XCTUnwrap(try source(q)["files_list"] as? [String: Any])
        XCTAssertEqual(list["filter"] as? String, "no_sidecar")

        // Control API: preview only, no scan
        let (status, f) = try request(URL(string: "http://127.0.0.1:\(port)/api/v2/view")!, method: "POST",
                                      body: ["activate": "source_scan:\(q)"])
        XCTAssertEqual(status, 409, "\(f)")
        XCTAssertEqual(f["code"] as? String, "confirmation_required", "\(f)")
        XCTAssertNil(try source(q)["scan"], "no scan via the control API")

        // Scan now with the finger: job followed until done
        enterText(app, "source_scan:\(q)")
        var scan: [String: Any] = [:]
        let done = try waitFor(60) {
            scan = try source(q)["scan"] as? [String: Any] ?? [:]
            return scan["status"] as? String == "done"
        }
        XCTAssertTrue(done, "\(scan)")
        XCTAssertTrue((scan["message_code"] as? String ?? "").hasPrefix("scan_done"), "\(scan)")
        XCTAssertTrue(element(app, "scan_state:\(q)").exists, "status on screen")
        // After the scan the open list reloads (filter stays)
        d = try files(q)
        XCTAssertEqual(d.count, 0)
    }

    /// Read or change server settings (verwalten permission), against the local server 0.3.0
    func settings(_ s2: String, _ tok: String, _ body: [String: Any]? = nil) throws -> [String: Any] {
        let (status, e) = try request(URL(string: "\(s2)/api/v2/settings")!, method: body == nil ? "GET" : "PATCH",
                                      body: body, token: tok)
        XCTAssertEqual(status, 200, "settings: \(e)")
        return e
    }

    /// Scan now with checksums (server 0.3.0): outside the night window the job waits with a notice and can be
    /// cancelled (DELETE); without night window it computes SHA-256, the file list shows the checksum. The
    /// night window is turned off again afterwards (as before: not set).
    func testChecksumsRealServer() throws {
        guard let s2 = env["CINEVIA_SERVER2"], let tok = env["CINEVIA_SERVER2_TOKEN"] else {
            throw XCTSkip("CINEVIA_SERVER2/CINEVIA_SERVER2_TOKEN missing (local server 0.3.0)")
        }
        let before = try settings(s2, tok)
        guard before["conversion_night_window"] == nil || before["conversion_night_window"] is NSNull else {
            throw XCTSkip("Night window already set on the test server: \(before)")
        }
        // A window that now is not in (three to four hours later, local time same as UTC)
        let f = DateFormatter()
        f.dateFormat = "HH:00"
        let window = f.string(from: Date().addingTimeInterval(3 * 3600)) + "-" + f.string(from: Date().addingTimeInterval(4 * 3600))
        // Clean up even after a failure (continueAfterFailure = false ends the test without defer)
        addTeardownBlock { [self] in _ = try? settings(s2, tok, ["conversion_night_window": NSNull()]) }
        _ = try settings(s2, tok, ["conversion_night_window": window])

        // The server computes only missing checksums; a changed file time discards the old one on the next scan.
        // To make the test repeatable, the test server's movies get the current time (content stays).
        var newlyStamped = 0
        if let movies = env["CINEVIA_SERVER2_MOVIES"] {
            let fm = FileManager.default
            for n in (try? fm.subpathsOfDirectory(atPath: movies)) ?? [] where n.hasSuffix(".mkv") {
                try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: movies + "/" + n)
                newlyStamped += 1
            }
        }
        let q = "src-movies"
        let app = start(s2, token: tok)
        print("CHECKSUMS newly stamped: \(newlyStamped)")
        // A switch in the list reacts only to the switch itself (right), not to the middle of the row
        enterText(app, "source_checksums:\(q)", shouldTap: false)
        element(app, "source_checksums:\(q)").coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        let sw = element(app, "source_checksums:\(q)")
        XCTAssertTrue(try waitFor(5) { try source(q)["with_checksums"] as? Bool == true },
                      "Checksums switch on: \((try? source(q)) ?? [:]), element \(sw.frame) value \(String(describing: sw.value)), window \(app.windows.firstMatch.frame)")
        XCTAssertTrue(element(app, "checksums_hint:\(q)").exists, "notice for the switch")

        // Waits for the night window, notice on screen; cancel with the finger
        enterText(app, "source_scan:\(q)")
        var scan: [String: Any] = [:]
        if newlyStamped == 0 {
            // Without newly stamped movies there is (from the second run on) nothing to compute and so nothing to wait for
            let end = try waitFor(60) { (try source(q)["scan"] as? [String: Any])?["status"] as? String == "done" }
            XCTAssertTrue(end)
            throw XCTSkip("CINEVIA_SERVER2_MOVIES missing: waiting for the night window and cancelling can only be checked on the first run")
        }
        let waiting = try waitFor(60) {
            scan = try source(q)["scan"] as? [String: Any] ?? [:]
            return scan["waiting_on_night_window"] as? Bool == true
        }
        XCTAssertTrue(waiting, "\(scan)")
        XCTAssertEqual(scan["message_code"] as? String, "scan_checksums_waiting", "\(scan)")
        XCTAssertEqual(scan["checksums"] as? Bool, true, "\(scan)")
        XCTAssertTrue(element(app, "scan_night_window:\(q)").waitForExistence(timeout: 10), "night window notice")
        let hint = element(app, "scan_state:\(q)").label
        XCTAssertTrue(hint.contains(window.prefix(5)), "window in the notice: \(hint)")
        print("CHECKSUMS waiting: \(hint)")
        enterText(app, "source_scan_cancel:\(q)")
        let fromPoint = try waitFor(30) {
            scan = try source(q)["scan"] as? [String: Any] ?? [:]
            return scan["status"] as? String == "canceled"
        }
        XCTAssertTrue(fromPoint, "\(scan)")
        XCTAssertFalse(element(app, "source_scan_cancel:\(q)").exists, "no cancel after cancellation")

        // Without night window: computes until done, progress by bytes, checksum in the file list
        _ = try settings(s2, tok, ["conversion_night_window": NSNull()])
        enterText(app, "source_scan:\(q)")
        var codes = Set<String>()
        let done = try waitFor(180) {
            scan = try source(q)["scan"] as? [String: Any] ?? [:]
            if let c = scan["message_code"] as? String { codes.insert(c) }
            return scan["status"] as? String == "done"
        }
        print("CHECKSUMS codes: \(codes.sorted()), end: \(scan)")
        XCTAssertTrue(done, "\(scan)")
        XCTAssertEqual(scan["message_code"] as? String, "scan_done_with_checksums", "\(scan)")
        enterText(app, "source_content:\(q)")
        XCTAssertTrue(firstFile(app, q), "first file")
        let videos = try files(q).filter { $0["media_kind"] as? String == "video" }
        XCTAssertEqual(videos.count, 2, "\(videos)")
        XCTAssertTrue(videos.allSatisfy { ($0["sha256"] as? String)?.count == 64 }, "SHA-256 per video: \(videos)")
        let hasTotal = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS 'SHA-256'", "file:\(q):"))
        // The list builds only visible rows: at least one with checksum on screen (list_sources checks both)
        XCTAssertGreaterThanOrEqual(hasTotal.count, 1, "checksum in the file list on screen")
    }

    func testFindingsAndSourceLocked() throws {
        guard let mock = env["CINEVIA_FRAMES"] else { throw XCTSkip("CINEVIA_FRAMES missing (image-sources-mock.py)") }
        let q = "qu-demo"
        _ = try request(URL(string: mock + "/mock/reset")!, method: "POST", body: [:], token: nil)
        let app = start(mock, token: "demo")
        enterText(app, "source_findings:\(q)")
        var b: [String: Any] = [:]
        XCTAssertTrue(try waitFor(15) {
            b = try source(q)["findings"] as? [String: Any] ?? [:]
            return (b["findings"] as? [[String: Any]])?.count == 4
        }, "\(b)")
        XCTAssertEqual(b["disc_image_missing"] as? Int, 3)
        XCTAssertEqual(b["with_candidate"] as? Int, 2)
        XCTAssertEqual((b["suggestions"] as? [String: Int])?.count, 4, "\(b["suggestions"] ?? "")")
        let list = b["findings"] as? [[String: Any]] ?? []
        let move = try XCTUnwrap(list.first { $0["suggestion"] as? String == "move" })
        XCTAssertEqual((move["candidate"] as? [String: Any])?["matches"] as? String, "name_and_size")
        XCTAssertTrue((move["suggestion_display"] as? String ?? "").contains("move it back to"), "\(move)")
        let new = try XCTUnwrap(list.first { $0["suggestion"] as? String == "recompute" })
        XCTAssertTrue((new["suggestion_display"] as? String ?? "").contains("only matches by Size"), "\(new)")
        enterText(app, "finding:\(q):4", shouldTap: false)
        // The counter is above the findings; after scrolling to finding 4 it may be off screen (the list then does not create it)
        let counter = element(app, "findings_counter:\(q)")
        for _ in 0..<4 where !counter.exists { app.swipeDown(); Thread.sleep(forTimeInterval: 0.6) }
        XCTAssertTrue(counter.exists, "findings counter")
        // The same via the control API, read only
        let w = try control("/server/sources/findings?source=\(q)")
        XCTAssertEqual((w["findings"] as? [[String: Any]])?.count, 4, "\(w)")
        XCTAssertEqual(try request(URL(string: mock + "/mock/status")!, token: nil).1["findings"] as? Int, 2, "finger and control API")
        enterText(app, "source_findings:\(q)")
        XCTAssertTrue(try waitFor(5) { try source(q)["findings"] == nil }, "hidden")

        // Add source: the server rejects system folders, the message comes in the app's language
        enterText(app, "source_new_folder")
        element(app, "source_new_folder").typeText("/etc/cinevia")
        enterText(app, "source_create")
        let m = element(app, "source_create_message")
        XCTAssertTrue(m.waitForExistence(timeout: 10))
        XCTAssertTrue(m.label.contains("/etc/cinevia cannot be a source"), m.label)
        let (status, f) = try request(URL(string: "http://127.0.0.1:\(port)/api/v2/view")!, method: "POST",
                                      body: ["activate": "source_create"])
        XCTAssertEqual(status, 409, "\(f)")
        XCTAssertEqual(f["code"] as? String, "confirmation_required", "\(f)")
        XCTAssertEqual(try request(URL(string: mock + "/mock/status")!, token: nil).1["source_create"] as? Int, 1,
                       "only the finger creates")
    }

    func testRunningScanAndMore() throws {
        guard let mock = env["CINEVIA_FRAMES"] else { throw XCTSkip("CINEVIA_FRAMES missing (image-sources-mock.py)") }
        let q = "qu-demo"
        // Scan step 5 s: the running scan takes about 20 s, enough to tap even in a slow full run
        _ = try request(URL(string: mock + "/mock/reset")!, method: "POST", body: ["step": 5], token: nil)
        defer { _ = try? request(URL(string: mock + "/mock/reset")!, method: "POST", body: [:], token: nil) }
        let app = start(mock, token: "demo")
        enterText(app, "source_scan:\(q)", shouldTap: false)
        // A scan is already running (as if started from the web admin)
        let (s, running) = try request(URL(string: mock + "/api/v2/sources/\(q)/scan")!, method: "POST", body: [:], token: "demo")
        XCTAssertEqual(s, 202, "\(running)")
        let runningID = try XCTUnwrap(running["id"] as? String)
        enterText(app, "source_scan:\(q)")
        var scan: [String: Any] = [:]
        XCTAssertTrue(try waitFor(10) {
            scan = try source(q)["scan"] as? [String: Any] ?? [:]
            return scan["job_id"] as? String == runningID
        }, "follows the running one: \(scan)")
        XCTAssertTrue(try waitFor(60) {
            scan = try source(q)["scan"] as? [String: Any] ?? [:]
            return scan["status"] as? String == "done"
        }, "\(scan)")
        XCTAssertEqual(scan["message_code"] as? String, "scan_done")
        let snapshot = try request(URL(string: mock + "/mock/status")!, token: nil).1
        XCTAssertEqual(snapshot["scans"] as? Int, 1, "no second scan: \(snapshot)")
        XCTAssertEqual(snapshot["scan_409"] as? Int, 1, "\(snapshot)")

        // 51 files: 50, then More
        enterText(app, "source_content:\(q)")
        XCTAssertTrue(firstFile(app, q), "first file")
        XCTAssertEqual(try files(q).count, 50)
        enterText(app, "source_more:\(q)")
        XCTAssertTrue(try waitFor(15) { try files(q).count == 51 }, "after More")
        XCTAssertFalse(element(app, "source_more:\(q)").exists)

        // Filter twice: orphaned sidecars, with warning
        enterText(app, "source_filter:\(q)")
        var list: [String: Any] = [:]
        XCTAssertTrue(try waitFor(15) {
            list = try source(q)["files_list"] as? [String: Any] ?? [:]
            return list["filter"] as? String == "no_sidecar"
        }, "\(list["filter"] ?? "no list")")
        enterText(app, "source_filter:\(q)")
        var d: [[String: Any]] = []
        XCTAssertTrue(try waitFor(15) {
            d = try files(q)
            return (try source(q)["files_list"] as? [String: Any])?["filter"] as? String == "orphaned" && !d.isEmpty
        })
        XCTAssertEqual(d.count, 3, "\(d)")
        XCTAssertTrue(d.allSatisfy { $0["sidecar"] as? String == "orphaned" && $0["warning"] as? Bool == true }, "\(d)")
        enterText(app, "file:\(q):3", shouldTap: false)
        XCTAssertFalse(element(app, "file:\(q):4").exists)
    }
}

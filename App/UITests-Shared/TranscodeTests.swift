import XCTest

/// DVDs on devices without MPEG-2 against `scripts/convert-mock.py` (tit-2005 is a DVD with MPEG-2 there):
/// - tvOS and iOS: detail page with the card "This DVD needs to be converted once for this device", button
///   "Convert" with the real input (Siri Remote or tap), position in the queue, progress, then the converted
///   version (dat-9005) plays by itself.
/// - macOS: no card, the original (dat-2005) plays (VideoToolbox can decode MPEG-2).
/// - Without `maintain` (second mock with --without-maintain): notice to the administrator instead of the button.
/// - Job list (Settings > Jobs): other people's and own jobs, position, cancel own.
/// - Top of the job list (only without MPEG-2): "DVDs that need converting for this device" with count
///   (`GET /title?conversion=possible`), an entry opens the detail page.
/// - Convert all DVDs for this device (Engine 10, step 2): preview with numbers and skipped ones, then
///   confirm; afterwards four own waiting jobs and no DVD left open.
/// - Queue and converter settings (step 3): turn on the night window with the platform's input,
///   daily limit via the control API; without `manage` read-only.
/// - Converter without ffmpeg (server session 33; `POST /mock/without-ffmpeg`): notice in the queue and on the
///   server page.
/// - Failed jobs (Engine 11, item 2; `POST /mock/failed`): readable message (result_inconsistent with
///   details of the self-check, space_low, dvd_unreadable), "Retry" with the platform's input creates
///   a new job (`POST /jobs/{id}/retry`), the old one stays; via the control API retry_job.
/// - Series view (Hafenamt Lindholm, season 1 consists of episode DVDs in the mock): "Convert season for this
///   device" creates `POST /jobs/batch`; afterwards the button is gone and the DVD list is three shorter.
///
///     scripts/demo-server.sh --background
///     scripts/convert-mock.py --step 3 &
///     scripts/convert-mock.py --port 8794 --without-maintain &
///     scripts/convert-mock.py --port 8792 --without-manage &
///     scripts/convert-mock.py --port 8793 --converted --converted-file TestData/dvd_transcoded_169.mkv &
///     TEST_RUNNER_CINEVIA_TRANSCODE=http://127.0.0.1:8795 TEST_RUNNER_CINEVIA_TRANSCODE_WITHOUT=http://127.0.0.1:8794 \
///       TEST_RUNNER_CINEVIA_TRANSCODE_ANAMORPHIC=http://127.0.0.1:8793 \
///       TEST_RUNNER_CINEVIA_TRANSCODE_WITHOUT_MANAGE=http://127.0.0.1:8792 \
///       xcodebuild test … -only-testing:Cinevia-tvOS-UITests/TranscodeTests
@MainActor
final class TranscodeTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47896
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// `prepare`: mock paths requested after the reset, before the app starts
    func start(_ server: String, hold: Bool = false, prepare: [String] = []) async throws -> XCUIApplication {
        try await post("\(server)/mock/reset?hold=\(hold ? 1 : 0)")
        for p in prepare { try await post(server + p) }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", "demo", "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", token]
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func post(_ url: String) async throws {
        var r = URLRequest(url: URL(string: url)!, timeoutInterval: 10)
        r.httpMethod = "POST"
        _ = try await URLSession.shared.data(for: r)
    }

    /// Request to the app's control API; returns the JSON
    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: String]? = nil, status expected: Int = 200) async throws -> [String: Any] {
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
                let (d, a) = try await URLSession.shared.data(for: r)
                let status = (a as? HTTPURLResponse)?.statusCode ?? 0
                XCTAssertEqual(status, expected, "\(method) \(path): \(String(decoding: d, as: UTF8.self).prefix(300))")
                return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            } catch {
                last = "\(error)"
                try await Task.sleep(for: .seconds(1))  // control API still starting
            }
        }
        XCTFail("Control API not reachable: \(last)")
        return [:]
    }

    /// Waits until the app is paired with the server (pairing from -server runs alongside at launch)
    func waitForServer() async throws {
        for _ in 0..<30 {
            let s = try await control("GET", "/server")
            let l = (s["servers"] as? [[String: Any]]) ?? []
            if l.contains(where: { $0["paired"] as? Bool == true }) || s["paired"] as? Bool == true { return }
            try await Task.sleep(for: .seconds(1))
        }
        XCTFail("App not paired")
    }

    /// Find an element; on the iPhone it is often below the page header (lists create rows only when scrolling)
    func find(_ app: XCUIApplication, _ id: String, timeout: Double = 15) -> Bool {
        let e = element(app, id)
        if e.waitForExistence(timeout: timeout / 3) { return true }
        #if os(iOS)
        for _ in 0..<6 where !e.exists {
            app.swipeUp()
            if e.waitForExistence(timeout: 1.5) { return true }
        }
        #elseif os(tvOS)
        // Rows off screen are not in the tree: down with the remote (the queue has become longer with "running since"
        // and "next done", the converter section slides below the edge)
        for _ in 0..<15 where !e.exists {
            XCUIRemote.shared.press(.down)
            if e.waitForExistence(timeout: 1) { return true }
        }
        #endif
        return e.waitForExistence(timeout: timeout / 3)
    }

    func openDVD(_ app: XCUIApplication) async throws {
        try await waitForServer()
        try await control("POST", "/view", ["title_id": "tit-2005"])
        XCTAssertTrue(element(app, "convert").waitForExistence(timeout: 5) || find(app, "play:dat-2005", timeout: 20),
                      "detail page of the DVD")
    }

    /// Press a button with the platform's input: Siri Remote (focus via the control API; if the row is off screen,
    /// move down to it with the key), tap, click
    func pressButton(_ app: XCUIApplication, _ id: String) async throws {
        let e = element(app, id)
        XCTAssertTrue(find(app, id), id)
        #if os(tvOS)
        var a = try await control("POST", "/view", ["focus": id])
        for _ in 0..<25 where a["focus"] as? String != id {
            XCUIRemote.shared.press(.down)
            try await Task.sleep(for: .milliseconds(400))
            a = try await control("GET", "/view")
        }
        XCTAssertEqual(a["focus"] as? String, id, "focus")
        try await Task.sleep(for: .seconds(1))
        XCUIRemote.shared.press(.select)
        #elseif os(iOS)
        e.tap()
        #else
        e.click()
        #endif
    }

    func state() async throws -> [String: Any] { try await control("GET", "/state") }

    func testCardTranscodeAndPlay() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        let app = try await start(server)
        try await openDVD(app)
        #if os(macOS)
        // The Mac can play MPEG-2: no card, the original plays
        XCTAssertFalse(element(app, "convert").exists, "no card on the Mac")
        try await control("POST", "/playback", ["title_id": "tit-2005"])
        let z = try await state()
        XCTAssertEqual(z["file_id"] as? String, "dat-2005", "original on the Mac: \(z)")
        #else
        // The header does not call the DVD unplayable, it leads to the card
        let play = (try await control("GET", "/view")["elements"] as? [[String: Any]] ?? []).first { $0["id"] as? String == "play:dat-2005" }
        XCTAssertEqual(play?["text"] as? String, "Convert before playing", "\(play ?? [:])")
        XCTAssertTrue(find(app, "convert"), "card")
        try await pressButton(app, "transcode_create")
        let snapshot = element(app, "transcode_state")
        XCTAssertTrue(snapshot.waitForExistence(timeout: 10), "job status")
        print("TRANSCODE status 1: \(snapshot.label)")
        XCTAssertTrue(snapshot.label.contains("2"), "position 2: \(snapshot.label)")
        XCTAssertTrue(element(app, "transcode_playing_next").exists, "notice: plays afterwards")
        XCTAssertFalse(element(app, "transcode_create").exists, "no second button")
        // Running: progress with time left
        XCTAssertTrue(element(app, "transcode_progress").waitForExistence(timeout: 30), "progress")
        print("TRANSCODE status 2: \(element(app, "transcode_state").label)")
        let a = try await control("GET", "/jobs?title_id=tit-2005")
        let u = a["convert"] as? [String: Any]
        print("TRANSCODE auftraege_lesen: \(u ?? [:])")
        XCTAssertEqual(u?["playing_next"] as? Bool, true)
        // Done: the converted version plays by itself
        var z: [String: Any] = [:]
        for _ in 0..<40 {
            z = try await state()
            if z["file_id"] as? String == "dat-9005" { break }
            try await Task.sleep(for: .seconds(1))
        }
        print("TRANSCODE state: \(z["status"] ?? "-") \(z["file_id"] ?? "-")")
        XCTAssertEqual(z["file_id"] as? String, "dat-9005", "converted version plays")
        #endif
    }

    /// Aspect ratio of the converted version (finding dat-995 on the iPad: 720x576 square instead of 16:9). Third mock
    /// with `--converted --converted-file TestData/dvd_transcoded_169.mkv` (SAR 64:45, DisplayUnit 3) on port 8793:
    /// diagnostics report the display aspect ratio of the shown picture, on all three systems.
    func testAspectRatioTranscoded() async throws {
        guard let server = env["CINEVIA_TRANSCODE_ANAMORPHIC"] else {
            throw XCTSkip("CINEVIA_TRANSCODE_ANAMORPHIC missing (convert-mock --converted-file)")
        }
        _ = try await start(server)
        try await waitForServer()
        _ = try await control("POST", "/playback", ["title_id": "tit-2005", "file_id": "dat-9005"])
        var d: [String: Any] = [:]
        for _ in 0..<30 {
            d = try await control("GET", "/diagnostics")
            if d["readyForDisplay"] as? Bool == true, d["displayedSize"] != nil { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        print("TRANSCODE aspect ratio: \(d["displayedSize"] ?? "-") display \(d["displayedAspect"] ?? "-") pixel \(d["pixelAspect"] ?? "-")")
        XCTAssertEqual(d["displayedSize"] as? String, "720x576")
        XCTAssertEqual(d["pixelAspect"] as? String, "64:45")
        XCTAssertEqual(d["displayedAspect"] as? String, "16:9")
        let z = try await state()
        XCTAssertEqual(z["file_id"] as? String, "dat-9005")
    }

    /// Play attempt via the control API (like a Continue Watching click): 409 transcode_required, detail page with card
    func testPlayAttemptShowsCard() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        #if os(macOS)
        throw XCTSkip("The Mac can play MPEG-2")
        #else
        let app = try await start(server)
        try await waitForServer()
        let f = try await control("POST", "/playback", ["title_id": "tit-2005"], status: 409)
        XCTAssertEqual(f["code"] as? String, "transcode_required", "\(f)")
        XCTAssertTrue(find(app, "convert"), "card after the play attempt")
        XCTAssertTrue(find(app, "transcode_create"))
        #endif
    }

    func testWithoutMaintenanceHint() async throws {
        guard let server = env["CINEVIA_TRANSCODE_WITHOUT"] else { throw XCTSkip("CINEVIA_TRANSCODE_WITHOUT missing (--without-maintain)") }
        #if os(macOS)
        throw XCTSkip("The Mac can play MPEG-2")
        #else
        let app = try await start(server)
        try await openDVD(app)
        XCTAssertTrue(find(app, "convert"), "card")
        XCTAssertTrue(find(app, "transcode_hint"), "notice to the administrator")
        XCTAssertFalse(element(app, "transcode_create").exists, "no button without pflegen")
        #endif
    }

    /// Opens Settings > Jobs (like the job list test)
    func openTasks(_ app: XCUIApplication) async throws {
        try await control("POST", "/view", ["screen": "settings"])
        #if os(tvOS)
        XCTAssertTrue(element(app, "jobs").waitForExistence(timeout: 15))
        try await control("POST", "/view", ["activate": "jobs"])
        #else
        try await pressButton(app, "jobs")
        #endif
    }

    func testDVDsToTranscodeAndSeason() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        let app = try await start(server, hold: true)
        try await waitForServer()
        let before = try await control("GET", "/pending-transcodes")
        print("TRANSCODE umzuwandeln_lesen: \(before)")
        #if os(macOS)
        XCTAssertEqual(before["count"] as? Int, 0, "Mac plays MPEG-2: nothing to convert")
        try await openTasks(app)
        XCTAssertTrue(find(app, "job:job-2"), "list present")
        XCTAssertFalse(element(app, "to_transcode").exists, "no section on the Mac")
        #else
        XCTAssertEqual(before["count"] as? Int, 4, "DVD title and three episodes")
        try await openTasks(app)
        let header = element(app, "to_transcode")
        XCTAssertTrue(find(app, "to_transcode"), "DVDs section")
        print("TRANSCODE section: \(header.label)")
        XCTAssertTrue(header.label.contains("4"), "count in the header: \(header.label)")
        XCTAssertTrue(find(app, "to_transcode:tit-2101"), "episode DVD in the list")
        // Entry opens the detail page with the card
        try await pressButton(app, "to_transcode:tit-2005")
        XCTAssertTrue(find(app, "convert", timeout: 20), "detail page with card")

        // Series view: convert season 1
        try await control("POST", "/view", ["screen": "library", "search": "Hafenamt"])
        XCTAssertTrue(find(app, "series:ser-n-hafenamt-lindholm", timeout: 20), "series in the library")
        try await control("POST", "/view", ["activate": "series:ser-n-hafenamt-lindholm"])
        XCTAssertTrue(find(app, "season_transcode:1", timeout: 20), "convert season button")
        XCTAssertFalse(element(app, "season_transcode:2").exists, "season 2 without DVDs")
        #if os(tvOS)
        try await control("POST", "/view", ["activate": "season_transcode:1"])
        #else
        try await pressButton(app, "season_transcode:1")
        let yes = element(app, "season_transcode_yes")
        XCTAssertTrue(yes.waitForExistence(timeout: 10), "confirmation prompt")
        yes.tap()
        #endif
        XCTAssertTrue(find(app, "season_transcode_state:1", timeout: 15), "result below the season")
        print("TRANSCODE batch: \(element(app, "season_transcode_state:1").label)")
        for _ in 0..<10 where element(app, "season_transcode:1").exists { try await Task.sleep(for: .seconds(1)) }
        XCTAssertFalse(element(app, "season_transcode:1").exists, "button gone, episodes waiting")
        let l = try await control("GET", "/jobs")
        let own = ((l["items"] as? [[String: Any]]) ?? []).filter { $0["own"] as? Bool == true && $0["status"] as? String == "waiting" }
        XCTAssertEqual(Set(own.compactMap { $0["title_id"] as? String }), ["tit-2101", "tit-2102", "tit-2103"], "three own jobs")
        let after = try await control("GET", "/pending-transcodes")
        XCTAssertEqual(after["count"] as? Int, 1, "only the DVD tit-2005 left")
        #endif
    }

    /// Request with any JSON body (numbers, null)
    @discardableResult
    func controlJSON(_ method: String, _ path: String, _ body: [String: Any], status expected: Int = 200) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 60)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (d, a) = try await URLSession.shared.data(for: r)
        XCTAssertEqual((a as? HTTPURLResponse)?.statusCode, expected, "\(method) \(path): \(String(decoding: d, as: UTF8.self).prefix(300))")
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    /// Reset the demo server's settings (behind the mock) so the tests do not interfere with each other
    func resetSettings(_ server: String) async throws {
        var r = URLRequest(url: URL(string: "\(server)/api/v2/settings")!, timeoutInterval: 10)
        r.httpMethod = "PATCH"
        r.setValue("Bearer demo", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = Data(#"{"reset": true}"#.utf8)
        let (d, a) = try await URLSession.shared.data(for: r)
        // Not silently: with the settings of the test before, a test turns red or green depending on the order
        XCTAssertEqual((a as? HTTPURLResponse)?.statusCode, 200, "PATCH /settings reset: \(String(decoding: d, as: UTF8.self).prefix(300))")
    }

    /// The helper itself: a night window set before is gone afterwards (regression list UMW-104). Only against the mock
    func testResetSettings() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        func settings(_ method: String, _ body: String? = nil) async throws -> [String: Any] {
            var r = URLRequest(url: URL(string: "\(server)/api/v2/settings")!, timeoutInterval: 10)
            r.httpMethod = method
            r.setValue("Bearer demo", forHTTPHeaderField: "Authorization")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = body.map { Data($0.utf8) }
            let (d, _) = try await URLSession.shared.data(for: r)
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: d) as? [String: Any], "\(method) /settings")
        }
        try await resetSettings(server)
        let standard = try await settings("GET")["conversion_night_window"] as? String
        let set = try await settings("PATCH", #"{"conversion_night_window": "01:00-02:00"}"#)
        XCTAssertEqual(set["conversion_night_window"] as? String, "01:00-02:00", "\(set)")
        try await resetSettings(server)
        let after = try await settings("GET")["conversion_night_window"] as? String
        XCTAssertEqual(after, standard, "default again")
        XCTAssertNotEqual(after, "01:00-02:00")
    }

    func testQueueAllDVDs() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        try await resetSettings(server)
        let app = try await start(server, hold: true)
        try await waitForServer()
        try await openTasks(app)
        #if os(macOS)
        XCTAssertTrue(find(app, "job:job-2"), "list present")
        XCTAssertFalse(element(app, "dvds_enqueue").exists, "Mac plays MPEG-2: no button")
        #else
        // Preview via the control API: only counts
        let probe = try await controlJSON("POST", "/jobs/enqueue", ["dry_run": true])
        print("TRANSCODE preview (control API): \(probe["lines"] ?? "-") \(probe["skipped"] ?? "-")")
        XCTAssertEqual(probe["new"] as? Int, 4)
        XCTAssertEqual(probe["movies"] as? Int, 1)
        XCTAssertEqual((probe["skipped"] as? [[String: Any]])?.count, 2, "two reasons")
        // With the platform's input: button, sheet with numbers and skipped ones, confirm
        try await pressButton(app, "dvds_enqueue")
        XCTAssertTrue(find(app, "enqueue_line:1", timeout: 20), "preview")
        let line = element(app, "enqueue_line:1").label
        print("TRANSCODE preview: \(line) | \(element(app, "enqueue_line:2").label)")
        XCTAssertTrue(line.contains("4") && line.contains("1") && line.contains("3"), line)
        XCTAssertTrue(find(app, "enqueue_skipped:skipped_disc_image_missing"), "missing disc image named")
        XCTAssertTrue(element(app, "enqueue_skipped:skipped_disc_image_missing").label.contains("4"), "with episodes")
        let before = try await control("GET", "/jobs")
        XCTAssertFalse(((before["items"] as? [[String: Any]]) ?? []).contains { $0["own"] as? Bool == true }, "preview creates nothing")
        try await pressButton(app, "enqueue_confirm")
        XCTAssertTrue(find(app, "enqueue_result", timeout: 20), "result in the list")
        print("TRANSCODE result: \(element(app, "enqueue_result").label)")
        XCTAssertFalse(element(app, "enqueue_confirm").exists, "sheet closed")
        let l = try await control("GET", "/jobs")
        let own = ((l["items"] as? [[String: Any]]) ?? []).filter { $0["own"] as? Bool == true && $0["status"] as? String == "waiting" }
        XCTAssertEqual(Set(own.compactMap { $0["title_id"] as? String }), ["tit-2005", "tit-2101", "tit-2102", "tit-2103"], "four own")
        let after = try await control("GET", "/pending-transcodes")
        XCTAssertEqual(after["count"] as? Int, 0, "no DVD left open")
        #endif
    }

    func testTranscoderSettings() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        try await resetSettings(server)
        let app = try await start(server, hold: true)
        try await waitForServer()
        try await openTasks(app)
        XCTAssertTrue(find(app, "transcoder_overview:1", timeout: 20), "queue")
        print("TRANSCODE queue: \(element(app, "transcoder_overview:1").label) | \(element(app, "transcoder_overview:2").label)")
        XCTAssertTrue(find(app, "transcoder_night_window"), "night window switch")
        XCTAssertFalse(element(app, "transcoder_window_from").exists, "no times without window")
        // Turn on the night window with the platform's input
        #if os(macOS)
        element(app, "transcoder_night_window").click()
        #elseif os(iOS)
        // The switch sits on the right of the row; a tap in the middle only hits the label
        element(app, "transcoder_night_window").coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        #else
        try await pressButton(app, "transcoder_night_window")
        #endif
        var e: [String: Any] = [:]
        for _ in 0..<10 {
            e = try await control("GET", "/transcoder/settings")
            if e["conversion_night_window"] as? String != nil { break }
            try await Task.sleep(for: .seconds(1))
        }
        XCTAssertEqual(e["conversion_night_window"] as? String, "23:00-06:30", "\(e)")
        XCTAssertTrue(find(app, "transcoder_window_from", timeout: 10), "start")
        // Daily limit via the control API, the overview names it afterwards
        let n = try await controlJSON("PATCH", "/transcoder/settings", ["conversion_per_day": 3])
        XCTAssertEqual(n["conversion_per_day"] as? Int, 3)
        let u = try await control("GET", "/transcoder/overview")
        XCTAssertEqual(u["per_day"] as? Int, 3, "\(u)")
        XCTAssertEqual(u["night_window"] as? String, "23:00-06:30")
        // Turn off with null
        let off = try await controlJSON("PATCH", "/transcoder/settings", ["conversion_night_window": NSNull(), "conversion_per_day": NSNull()])
        XCTAssertNil(off["conversion_night_window"] as? String, "\(off)")
        for _ in 0..<10 where element(app, "transcoder_window_from").exists { try await Task.sleep(for: .seconds(1)) }
        XCTAssertFalse(element(app, "transcoder_window_from").exists, "window off")
        try await resetSettings(server)

        // Without verwalten: read-only
        guard let without = env["CINEVIA_TRANSCODE_WITHOUT_MANAGE"] else { return }
        app.terminate()
        let app2 = try await start(without, hold: true)
        try await waitForServer()
        try await openTasks(app2)
        // tvOS does not expose the section header's identifier in the read-only section; the rows below it it does
        let section = find(app2, "transcoder_night_window", timeout: 20) || element(app2, "transcoder_settings").exists
        if !section {
            let ids = app2.descendants(matching: .any).allElementsBoundByIndex.map(\.identifier).filter { !$0.isEmpty }
            print("TRANSCODER visible identifiers: \(ids)")
        }
        XCTAssertTrue(section, "converter section")
        XCTAssertTrue(find(app2, "transcoder_night_window"), "night window read-only")
        XCTAssertEqual(element(app2, "transcoder_night_window").elementType == .switch, false, "no switch without verwalten")
        try await control("GET", "/transcoder/settings", status: 403)
    }

    /// Server session 33: a converter lacks ffmpeg (`POST /mock/without-ffmpeg`). The job list names it in the
    /// queue (`JobOverview.converter`), the server page shows the reason `converter_without_tool` from
    /// `GET /health`.
    func testTranscoderWithoutFfmpeg() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        let app = try await start(server, hold: true)
        try await post("\(server)/mock/without-ffmpeg")
        try await waitForServer()
        try await openTasks(app)
        XCTAssertTrue(find(app, "converter_without_tool", timeout: 20), "notice in the queue")
        print("TRANSCODE without ffmpeg: \(element(app, "converter_without_tool").label)")
        let u = try await control("GET", "/transcoder/overview")
        let l = (u["converter"] as? [[String: Any]]) ?? []
        XCTAssertEqual(l.first?["missing"] as? [String], ["ffmpeg"], "\(u)")
        XCTAssertNotNil(u["hint"] as? String)
        try await control("POST", "/view", ["screen": "server_state"])
        XCTAssertTrue(find(app, "server_hint:converter_without_tool", timeout: 20), "notice on the server page")
        let s = try await control("GET", "/server/status")
        let g = (s["reasons"] as? [[String: Any]]) ?? []
        XCTAssertEqual(g.first?["code"] as? String, "converter_without_tool", "\(s)")
        XCTAssertEqual(s["status"] as? String, "limited")
    }

    /// Files the disc could not be read completely (`POST /mock/damaged`): place on the detail page, list in the settings
    func testDamagedFile() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        let app = try await start(server, prepare: ["/mock/damaged", "/mock/damaged?title=tit-2101"])
        try await waitForServer()
        try await control("POST", "/view", ["title_id": "tit-2001"])
        XCTAssertTrue(element(app, "file_damaged").waitForExistence(timeout: 20), "notice on the detail page")
        let text = element(app, "file_damaged").label
        print("DAMAGED detail: \(text)")
        XCTAssertTrue(text.contains("45:41") && text.contains("55:18"), text)
        try await control("POST", "/view", ["screen": "damaged"])
        XCTAssertTrue(find(app, "damaged:tit-2001", timeout: 20), "list Read again")
        XCTAssertTrue(find(app, "damaged_progress", timeout: 20), "how far the check is")
        print("DAMAGED progress: \(element(app, "damaged_progress").label)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        // Episodes: the row in the series view says so
        try await control("POST", "/view", ["screen": "library"])
        try await control("POST", "/view", ["activate": "series:ser-n-hafenamt-lindholm"])
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Damaged")).firstMatch
            .waitForExistence(timeout: 20), "damaged episode in the series view")
        // An intact title says nothing
        try await control("POST", "/view", ["title_id": "tit-2003"])
        try await Task.sleep(for: .seconds(2))
        XCTAssertFalse(element(app, "file_damaged").exists, "intact title")
    }

    func testRetryFailed() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        let app = try await start(server, hold: true)
        try await post("\(server)/mock/failed")
        try await waitForServer()
        try await openTasks(app)
        XCTAssertTrue(find(app, "job:job-90"), "job with result_inconsistent")
        let line = element(app, "job:job-90").label
        print("TRANSCODE error: \(line)")
        XCTAssertTrue(line.contains("Seam 3") && line.contains("Audio 1"), "self-check details: \(line)")
        // Messages in the app's language, details and retryable via the control API
        let l = try await control("GET", "/jobs")
        let all = (l["items"] as? [[String: Any]]) ?? []
        func item(_ id: String) -> [String: Any] { all.first { $0["job_id"] as? String == id } ?? [:] }
        XCTAssertEqual(item("job-90")["message_code"] as? String, "result_inconsistent")
        XCTAssertEqual((item("job-90")["details"] as? [String])?.count, 3, "\(item("job-90"))")
        XCTAssertEqual(item("job-91")["message_code"] as? String, "space_low")
        XCTAssertTrue((item("job-91")["message"] as? String ?? "").contains("3 GB"), "\(item("job-91"))")
        XCTAssertEqual(item("job-92")["message_code"] as? String, "dvd_unreadable")
        for id in ["job-90", "job-91", "job-92", "job-93"] { XCTAssertEqual(item(id)["retryable"] as? Bool, true, id) }
        for id in ["job-1", "job-2"] { XCTAssertEqual(item(id)["retryable"] as? Bool, false, id) }
        XCTAssertFalse(element(app, "job_retry:job-1").exists, "do not retry finished ones")
        // Retry with the platform's input
        try await pressButton(app, "job_retry:job-90")
        var new: [String: Any]?
        for _ in 0..<15 where new == nil {
            try await Task.sleep(for: .seconds(1))
            let n = try await control("GET", "/jobs")
            new = (n["items"] as? [[String: Any]])?.first { $0["title_id"] as? String == "tit-2006" && $0["status"] as? String == "waiting" }
        }
        let id = try XCTUnwrap(new?["job_id"] as? String, "new job for tit-2006")
        XCTAssertEqual(new?["own"] as? Bool, true, "the new one counts as own")
        // The new one is at the top of the list (own first); scrolling back on the iPhone would swipe the sheet away
        let viewNode = try await control("GET", "/view")
        let ids = ((viewNode["elements"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }
        XCTAssertTrue(ids.contains("job:\(id)"), "new job in the list: \(ids.filter { $0.hasPrefix("job") })")
        XCTAssertTrue(element(app, "job:job-90").exists, "the old one stays")
        // Via the control API: retry job-92, not the finished one (409)
        let w = try await control("POST", "/jobs/job-92/retry")
        XCTAssertEqual((w["new"] as? [String: Any])?["title_id"] as? String, "tit-2003", "\(w)")
        try await control("POST", "/jobs/job-1/retry", status: 409)
    }

    func testTaskListAndCancel() async throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        let app = try await start(server, hold: true)
        try await waitForServer()
        let new = try await control("POST", "/jobs", ["title_id": "tit-2005"])
        let id = try XCTUnwrap(new["job_id"] as? String)
        try await control("POST", "/view", ["screen": "settings"])
        #if os(tvOS)
        // The button in the settings is not tied to any control API focus: like a click via the control API
        XCTAssertTrue(element(app, "jobs").waitForExistence(timeout: 15))
        try await control("POST", "/view", ["activate": "jobs"])
        #else
        try await pressButton(app, "jobs")
        #endif
        XCTAssertTrue(find(app, "job:\(id)"), "own job")
        XCTAssertTrue(find(app, "job:job-2"), "other's running job")
        XCTAssertTrue(find(app, "job:job-1"), "other's finished job")
        XCTAssertFalse(element(app, "job_cancel:job-2").exists, "do not cancel others' jobs")
        print("TRANSCODE list: \(element(app, "job:\(id)").label) | \(element(app, "job:job-2").label)")
        #if os(tvOS)
        // The confirmation dialog is awkward with the remote: cancel like a confirmed click via the control API
        try await control("POST", "/view", ["activate": "job_cancel:\(id)"])
        #else
        try await pressButton(app, "job_cancel:\(id)")
        let yes = element(app, "job_cancel_yes")
        XCTAssertTrue(yes.waitForExistence(timeout: 10), "confirmation")
        #if os(iOS)
        yes.tap()
        #else
        yes.click()
        #endif
        #endif
        for _ in 0..<10 where element(app, "job_cancel:\(id)").exists { try await Task.sleep(for: .seconds(1)) }
        let l = try await control("GET", "/jobs")
        let own = (l["items"] as? [[String: Any]])?.first { $0["job_id"] as? String == id }
        XCTAssertEqual(own?["status"] as? String, "canceled", "\(own ?? [:])")
        XCTAssertFalse(element(app, "job_cancel:\(id)").exists, "button gone")
    }
}

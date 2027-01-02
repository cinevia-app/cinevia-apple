import XCTest

/// Subtitle recognition (server ad55d70, `recognize_subtitles`). Since Engine 30 against the demo server of the server repo
/// (`mcp-beispielserver --demo … --converter-demo`, submodule 539b00f): tit-2001 has the image tracks 3 (VobSub, ger)
/// and 6 (PGS, eng) in the demo catalog (`bitmapSubtitle`; 4 and 5 are the text tracks of the test medium), a simulated converter recognizes them in just under 4 s and stores
/// track 10001, with the server's codes.
/// - `testRecognitionAndTrackSelection` (demo server): a button per image track with the platform's input (Siri Remote or tap);
///   a second creation via the control API while the job is open returns the same one; status, no second button;
///   done: "Recognised … (track 10001)". Playback: 10001 in list_tracks with `detected` and "· recognized", selectable,
///   HUD value `subtitles_recognized`; the German preselection takes a text track of the file, not the recognized one.
/// - `testWithoutTesseract` (second demo server with `--converter-without-tesseract`): notice with the next step,
///   the job waits.
/// - `testErrorThenTesseractAdded` stays on `scripts/image-sources-mock.py`: the demo server cannot produce a
///   recognition error (`subtitle_invalid`) on demand nor add tesseract at runtime.
///   Independent of the test order (Engine 34): `start(…, mock: true)` resets the mock (forgets its recognition
///   jobs, recognized tracks and switches), and the mock does not pass through recognition jobs from its server's
///   `GET /jobs`. Previously, in front of the demo server, the finished job for track 3 from
///   `testRecognitionAndTrackSelection` came through (no button for track 3, red in the full suites). So the mock may sit in front of
///   the demo server or the server without tesseract; the test checks the initial state itself.
///
///     scripts/demo-server.sh --background                                        # 8799, with the simulated converter
///     DEMO_WITHOUT_TESSERACT=1 DEMO_PORT=8786 scripts/demo-server.sh --background # 8786
///     scripts/image-sources-mock.py --port 8785 --target http://127.0.0.1:8799 & # or in front of 8786
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 TEST_RUNNER_CINEVIA_DEMO_WITHOUT_TESSERACT=http://127.0.0.1:8786 \
///     TEST_RUNNER_CINEVIA_FRAMES=http://127.0.0.1:8785 xcodebuild test … -only-testing:Cinevia-tvOS-UITests/RecognitionTests
///
/// The demo server keeps recognized tracks in memory: restart it fresh before a repetition.
@MainActor
final class RecognitionTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47897
    let token = "t"
    let file = "dat-2001"
    /// PGS track in the demo catalog (4 and 5 are the text tracks of the test medium); on the mock it is track 4
    let pgs = 6

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Request to the mock or the control API; returns status and JSON
    @discardableResult
    func request(_ url: String, _ method: String = "GET", _ body: [String: Any]? = nil, token: String? = nil) async throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: url)!, timeoutInterval: 30)
        r.httpMethod = method
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var last = ""
        for _ in 0..<20 {
            do {
                let (d, a) = try await URLSession.shared.data(for: r)
                return ((a as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:])
            } catch {
                last = "\(error)"
                try await Task.sleep(for: .seconds(1))  // control API is still starting
            }
        }
        XCTFail("\(url) unreachable: \(last)")
        return (0, [:])
    }

    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: Any]? = nil, status expected: Int = 200) async throws -> [String: Any] {
        let (s, j) = try await request("http://127.0.0.1:\(port)/api/v2\(path)", method, body, token: token)
        XCTAssertEqual(s, expected, "\(method) \(path): \(j)")
        return j
    }

    func start(_ server: String, mock: Bool = false) async throws -> XCUIApplication {
        if mock { try await request(server + "/mock/reset", "POST", ["step": 2]) }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", "demo", "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", token, "-diagnose"]
        app.launch()
        for _ in 0..<30 {
            let s = try await control("GET", "/server")
            let l = (s["servers"] as? [[String: Any]]) ?? []
            if l.contains(where: { $0["paired"] as? Bool == true }) || s["paired"] as? Bool == true { return app }
            try await Task.sleep(for: .seconds(1))
        }
        XCTFail("App not paired")
        return app
    }

    /// View elements by identifier
    func elements() async throws -> [String: [String: Any]] {
        let a = try await control("GET", "/view")
        var r: [String: [String: Any]] = [:]
        for e in (a["elements"] as? [[String: Any]]) ?? [] { if let id = e["id"] as? String { r[id] = e } }
        return r
    }

    /// Waits until the view has an element with this identifier (and it satisfies the condition)
    func waitFor(on id: String, seconds: Int = 30, _ condition: @escaping ([String: Any]) -> Bool = { _ in true }) async throws -> [String: Any] {
        for _ in 0..<(seconds * 2) {
            if let e = try await elements()[id], condition(e) { return e }
            try await Task.sleep(for: .milliseconds(500))
        }
        let present = try await elements().filter { $0.key.hasPrefix("recognize") }.map { "\($0.key): \($0.value["details"] ?? "-")" }.sorted()
        XCTFail("\(id) did not appear: \(present)")
        return [:]
    }

    /// Find an element; on the iPhone below the page header (scroll), on tvOS with the down button
    func find(_ app: XCUIApplication, _ id: String, timeout: Double = 15) -> Bool {
        let e = element(app, id)
        if e.waitForExistence(timeout: timeout / 3) { return true }
        #if os(iOS)
        for _ in 0..<8 where !e.exists {
            app.swipeUp()
            if e.waitForExistence(timeout: 1.5) { return true }
        }
        #elseif os(tvOS)
        for _ in 0..<20 where !e.exists {
            XCUIRemote.shared.press(.down)
            if e.waitForExistence(timeout: 1) { return true }
        }
        #endif
        return e.waitForExistence(timeout: timeout / 3)
    }

    /// Press a button with the platform's input: Siri Remote (focus via the control API, otherwise down), tap
    func pressButton(_ app: XCUIApplication, _ id: String) async throws {
        XCTAssertTrue(find(app, id), id)
        #if os(tvOS)
        var a = try await control("POST", "/view", ["focus": id])
        for _ in 0..<25 where a["focus"] as? String != id {
            XCUIRemote.shared.press(.down)
            try await Task.sleep(for: .milliseconds(400))
            a = try await control("GET", "/view")
        }
        XCTAssertEqual(a["focus"] as? String, id, "Focus")
        try await Task.sleep(for: .seconds(1))
        XCUIRemote.shared.press(.select)
        #else
        element(app, id).tap()
        #endif
    }

    func openTitle(_ app: XCUIApplication) async throws {
        try await control("POST", "/view", ["title_id": "tit-2001"])
        _ = try await waitFor(on: "play:\(file)")
    }

    func testRecognitionAndTrackSelection() async throws {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo-server.sh with --transcoder-demo)") }
        let app = try await start(demo)
        try await openTitle(app)
        // Background image of the demo server (demo-server.sh creates it with demo-background.py)
        let backdrop = try await waitFor(on: "background", seconds: 15) { ($0["details"] as? String)?.hasPrefix("present") == true }
        XCTAssertTrue((backdrop["details"] as? String)?.hasPrefix("present") == true, "Background image: \(backdrop)")
        // One button per image track, the file's text tracks have none
        let before = try await elements()
        XCTAssertNil(before["recognize_state:\(file):3"], "Track 3 already recognized: restart the demo server fresh before the run")
        XCTAssertNotNil(before["recognize:\(file):3"], "VobSub button")
        XCTAssertNotNil(before["recognize:\(file):\(pgs)"], "PGS button")
        XCTAssertEqual(before.keys.filter { $0.hasPrefix("recognize:\(file):") }.count, 2, "only the image tracks")

        try await pressButton(app, "recognize:\(file):3")
        // Immediately a second creation: the simulated converter needs just under 4 s, the job is surely still open,
        // so the same one (200 instead of 201 on the server)
        let other = try await control("POST", "/jobs", ["kind": "recognize_subtitles", "file_id": file, "track": 3])
        XCTAssertEqual(other["track"] as? Int, 3)
        let snapshot = try await waitFor(on: "recognize_state:\(file):3", seconds: 15)
        let job = ((snapshot["details"] as? String) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("job-") }.map { String($0.split(separator: " ")[0]) }
        XCTAssertNotNil(job, "Job in the status: \(snapshot)")
        XCTAssertEqual(other["job_id"] as? String, job, "the same job")
        // No second button while it is open (if it is already done, the button is gone as well)
        let open = try await elements()
        XCTAssertNil(open["recognize:\(file):3"], "Button gone while the job is open")
        // Done: recognized track 10001
        let done = try await waitFor(on: "recognize_state:\(file):3", seconds: 40) { ($0["details"] as? String)?.contains("detected 10001") == true }
        XCTAssertTrue((done["details"] as? String)?.contains("ocr.vtt") == true, "\(done)")
        // Message code of the demo server (539b00f): subtitles_recognized, text from ServerMessages.xcstrings
        XCTAssertTrue((done["details"] as? String)?.contains("subtitles_recognized") == true, "Message code: \(done)")
        XCTAssertTrue(find(app, "recognize_state:\(file):3"), "Status on screen")
        // The PGS track still offers it (different language)
        let after = try await elements()
        XCTAssertNotNil(after["recognize:\(file):\(pgs)"])

        // Playback: track 10001 recognized; the German preselection takes a text track of the file, not the recognized one
        try await control("POST", "/playback", ["title_id": "tit-2001"])
        var tracks: [[String: Any]] = []
        for _ in 0..<40 {
            tracks = (try await control("GET", "/tracks")["tracks"] as? [[String: Any]]) ?? []
            if tracks.contains(where: { $0["number"] as? Int == 10001 }) { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let detected = try XCTUnwrap(tracks.first { $0["number"] as? Int == 10001 }, "Track 10001: \(tracks)")
        XCTAssertEqual(detected["recognized"] as? Bool, true)
        XCTAssertEqual(detected["source"] as? String, "file")
        XCTAssertTrue((detected["details"] as? String)?.hasSuffix("· recognized") == true, "\(detected)")
        XCTAssertEqual(tracks.first { $0["number"] as? Int == 10003 }?["recognized"] as? Bool, nil, "Image track not recognized")
        try await control("POST", "/subtitles", ["language": "ger"])
        let afterLanguage = (try await control("GET", "/tracks"))["tracks"] as? [[String: Any]] ?? []
        XCTAssertNotEqual(afterLanguage.first { $0["selected"] as? Bool == true && $0["kind"] as? String == "subtitles" }?["number"] as? Int, 10001,
                          "by language not the recognized one")
        try await control("POST", "/subtitles", ["track": 10001])
        try await control("PATCH", "/diagnostics/overlay", ["on": true])
        var hud: [String: Any] = [:]
        for _ in 0..<20 {
            hud = (try await control("GET", "/diagnostics")["hud"] as? [String: Any]) ?? [:]
            if hud["subtitles_recognized"] != nil { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(hud["subtitles_recognized"] as? Bool, true, "HUD: \(hud.keys.sorted())")
        // The track list names it on screen
        try await control("POST", "/view", ["activate": "tracks"])
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'ocr.vtt'")).firstMatch.waitForExistence(timeout: 10),
                      "Track list")
    }

    func testWithoutTesseract() async throws {
        guard let without = env["CINEVIA_DEMO_WITHOUT_TESSERACT"] else {
            throw XCTSkip("CINEVIA_DEMO_WITHOUT_TESSERACT missing (DEMO_WITHOUT_TESSERACT=1 DEMO_PORT=8786 demo-server.sh)")
        }
        let app = try await start(without)
        try await openTitle(app)
        // Without tesseract a job waits forever; if an earlier run (other platform) created it, it is already
        // there and there is no button: then the status is enough
        if try await elements()["recognize:\(file):\(pgs)"] != nil {
            try await pressButton(app, "recognize:\(file):\(pgs)")
        }
        let hint = try await waitFor(on: "recognize_hint:\(file):\(pgs)", seconds: 20)
        XCTAssertTrue((hint["text"] as? String)?.contains("tesseract") == true, "\(hint)")
        XCTAssertTrue(find(app, "recognize_hint:\(file):\(pgs)"), "Notice on screen")
        let waiting = try await elements()["recognize_state:\(file):\(pgs)"]
        XCTAssertTrue((waiting?["details"] as? String)?.contains("waiting") == true, "\(String(describing: waiting))")
    }

    /// On the mock: error on demand and tesseract added at runtime (the demo server cannot do that)
    func testErrorThenTesseractAdded() async throws {
        guard let mock = env["CINEVIA_FRAMES"] else { throw XCTSkip("CINEVIA_FRAMES missing (image-sources-mock.py)") }
        let app = try await start(mock, mock: true)
        try await request(mock + "/mock/without-tesseract", "POST", ["on": true])
        try await openTitle(app)
        // Initial state: both image tracks of the mock offer recognition, regardless of what was recognized earlier in the run
        let start = try await elements()
        XCTAssertNotNil(start["recognize:\(file):3"], "Track 3 button (mock reset?): \(start.keys.filter { $0.hasPrefix("recognize") }.sorted())")
        XCTAssertNotNil(start["recognize:\(file):4"], "Track 4 button")
        try await pressButton(app, "recognize:\(file):4")
        _ = try await waitFor(on: "recognize_hint:\(file):4", seconds: 20)

        // tesseract present, but the result is invalid: error with code, then "again"
        try await request(mock + "/mock/without-tesseract", "POST", ["on": false])
        try await request(mock + "/mock/recognize-error", "POST", ["on": true])
        try await control("POST", "/view", ["activate": "recognize:\(file):3"])
        let failure = try await waitFor(on: "recognize_state:\(file):3", seconds: 40) { ($0["details"] as? String)?.contains("subtitle_invalid") == true }
        XCTAssertTrue((failure["details"] as? String)?.contains("error") == true, "\(failure)")
        XCTAssertTrue(find(app, "recognize_code:\(file):3"), "Code on screen")
        let again = try await elements()
        XCTAssertNotNil(again["recognize:\(file):3"], "recognize again")
        // Track 4 runs now (tesseract present) and finishes
        _ = try await waitFor(on: "recognize_state:\(file):4", seconds: 40) { ($0["details"] as? String)?.contains("detected 1000") == true }
        let last = try await elements()
        XCTAssertNil(last["recognize_hint:\(file):4"], "Notice gone")
    }
}

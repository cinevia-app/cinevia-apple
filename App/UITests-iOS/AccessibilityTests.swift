import XCTest

/// Accessibility audit (XCUIApplication.performAccessibilityAudit) over the most important screens: library, series,
/// detail page, settings. Every finding is printed as a line "AUDIT <screen> | <kind> | <identifier> | <description>";
/// the test fails only on findings that are not in `known` (see docs/accessibility.md).
/// Runs in any language (`-testLanguage en`), identifiers instead of texts. Environment like MediaLibraryTests.
@MainActor
final class AccessibilityTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    private var open: [String] = []

    /// Findings that stay on purpose (reasoning in docs/accessibility.md, section "Known findings").
    /// Key: screen, kind and identifier up to the first ":" ("-" without identifier). They are system components
    /// (section headers and footers of lists, Done button, menu picker) that limit their font size themselves.
    static let known: Set<String> = [
        "library contrast -",                // name on the placeholder poster or poster as background of the tile name
        "library text-cropped -",      // tile name truncated after two lines; full in the button's VoiceOver label
        "library dynamic-type -",
        "library element -",                 // name/year on the placeholder poster: part of the tile button (label = name); not in every run            // subtitle line of the Continue Watching tiles (fixed tile width)
        "series element -",                     // text in the poster image (demo posters carry the title); the poster is decoration and hidden
        "detail element -",                    // ditto on the detail page
        "detail text-cropped -",         // plot text: fully shown (app screenshot 09.11.2026), hyphenation triggers the finding
        "series dynamic-type season",          // list section header: the system caps the size
        "series text-cropped -",          // "Continue with S01E02": button text in the header row, full in the VoiceOver label
        "detail text-cropped meta",      // description line ("Crime series by …") wrapped, like metadata meta
        "detail dynamic-type -",               // "Chapters (12)", playability reason (caption) in the list
        "settings contrast -",            // Done button (glass) and section footers in system color
        "settings dynamic-type -",        // Done button, picker label, section footer
        "settings dynamic-type performance_open", // button in the list row: size limited by the system, like jobs job_cancel
        "settings text-cropped -",  // picker value "Same as System (…)" truncated in the menu
        "metadata element -",                 // like detail: text in the demo poster
        "metadata text-cropped -",      // like detail: plot with hyphenation
        "metadata text-cropped meta",   // wrapped fields (original title, plot, cast): frame height = lines x line height, nothing truncated (FRAME output)
        // credit of the background image (tit-2002, TMDB) in the header: like meta; until 73d40f0 under "-" (Engine 45: fully
        // readable in the app's screenshot, build/check-49/ios-tit-2002.png, sentence in two lines, page in one)
        "metadata text-cropped image_credits_background_text",
        "metadata text-cropped image_credits_background_page",
        "metadata dynamic-type -",            // like detail
        "metadata dynamic-type play",          // "From the Beginning" in the list row, like "detail dynamic-type play"
        "metadata contrast meta",             // header over the darkened background image (demo server since fd36184): the audit measures against the image layer, also for the white plot text; on the screenshot 7-9:1 (secondary text) or 21:1 (white)
        "locked element -",                  // like detail: text in the demo poster
        "locked contrast -",                 // section header "Locked by the Age Rating" in system color
        // New UI (Engine 51): text over the background layer (image or blurred poster under two gradients);
        // the audit measures against the image layer without the gradients, like "metadata contrast meta"
        "series contrast -",
        "series contrast season",              // season heading (Palette.text, bold): white on almost black in the screenshot of 23.12.2026
        "detail contrast -",                   // heading "Edition" (Palette.text, bold) over the gradient on the left
        "convert contrast -",
        "locked text-cropped -",       // small navigation title "Title (Year)": the system truncates it, full in the header
        "convert text-cropped -",      // ditto
        "transcode-job text-cropped -", // ditto, plus text of the card in the list row (size limited by the system)
        "not-available text-cropped -",  // small navigation title
        "age_rating text-cropped -", // section footer "Enter the age rating PIN." (system, like settings)
        "filter contrast -",                   // like library
        "filter dynamic-type -",               // like library
        "filter text-cropped -",         // like library
        "convert element -",                 // detail page of the DVD with card: like detail (text in the demo poster)
        "convert text-cropped meta",   // like detail
        "convert dynamic-type -",            // heading and text of the card (headline, callout) in the list: like detail
        "convert dynamic-type transcode_create", // button in the list row: size limited by the system, like settings
        "detail dynamic-type transcode_create", // Pi: episode as DVD without converted version shows the card, like convert
        "detail dynamic-type play",       // demo server: episode with progress, "From the Beginning" as button in the list row, like jobs
        "transcode-job element -",         // like convert
        "transcode-job text-cropped meta",
        "transcode-job dynamic-type -",    // like convert, plus "Position 2 in the queue"
        "transcode-job contrast -",        // without element; on the app screenshot only primary text and secondary text on white
        "jobs dynamic-type job_cancel", // button in the list row, like settings
        "jobs dynamic-type -",            // section footer below "DVDs that need converting for this device" (system, like settings)
        "series dynamic-type -",                // button "Convert season for this device" in the list row, like jobs
        "jobs contrast -",                // section footers in system color (nearly passed), like settings
        "jobs contrast transcoder_overview", // section header "Queue" (system, nearly passed) with identifier, like transcoder_settings; in view as soon as the demo converter provides an overview
        "jobs dynamic-type dvds_enqueue", // button "Convert all DVDs for this device" in the list row, like job_cancel
        "jobs-transcoder contrast -",      // section footer, picker values and switches in system colors, like settings
        "jobs-transcoder dynamic-type -",  // switch and picker labels, section footer, like settings
        "jobs-transcoder dynamic-type job_cancel", // like jobs
        "jobs-transcoder contrast transcoder_settings", // section header "Converter" (system, nearly passed) with identifier; when it is in view (overview with running_since), like the headers without identifier
        "jobs-transcoder dynamic-type transcoder_settings", // the same section header, font from the system
        "enqueue contrast -",                // section headers and footers of the sheet in system color, like settings
        "enqueue contrast enqueue_cancel", // "Cancel" in the toolbar (glass), like the Done button
        "enqueue dynamic-type -",            // section header and footers, like settings
        "enqueue dynamic-type enqueue_cancel", // toolbar, like the Done button
        "enqueue dynamic-type enqueue_confirm", // button in the list row, like jobs
        "enqueue dynamic-type enqueue_single", // button in the list row, like jobs
        "enqueue text-cropped -",      // section footer (system, like age_rating)
        "not-available element -",          // detail page of an unavailable title: like detail (text in the demo poster)
        "not-available contrast meta",      // like metadata: header over the darkened background image
        "not-available text-cropped meta", // like metadata
        // credit of the background image (Engine 44) in the same header: like meta; fully readable in the app's screenshot
        // (build/check-48/ios-tit-2001.png, two lines of credit, two lines of page)
        "not-available text-cropped image_credits_background_text",
        "not-available text-cropped image_credits_background_page",
        "not-available dynamic-type -",     // like detail
        "not-available dynamic-type play", // like detail
        "not-available dynamic-type not_available", // notice as label in the list row, like the umwandeln card
        "not-available text-cropped not_available", // single line; the audit measures the frame of the row (370x52), not the text
        "not-playable dynamic-type -",     // section footer (system, like settings)
        "detail dynamic-type unavailable", // Pi: the opened title is currently unavailable (disc image missing); notice as label, like not-available
        "detail contrast meta",                // Pi: header lines (such as meta:folge "S01E05 · …") over the title's background image, like metadata
        "not-playable text-cropped -", // the same two-line section footer without element (system, like age_rating)
        "server_state contrast -",             // section headers/footers and LabeledContent values in system color (nearly passed), like settings; "Protocol" under the navigation bar while scrolling
        "server_state dynamic-type -",         // LabeledContent, switch, time picker, section footer: font from the system, like settings
        "server_state dynamic-type orphaned",  // row of the source in the list (caption), size limited by the system, like settings
        "server_state dynamic-type cleanup_text", // ditto
        "server_state contrast cleanup",    // button "Clean Up …" in the list row (system, nearly passed), like jobs
        "server_state dynamic-type cleanup", // ditto, like jobs job_cancel
        "server_state dynamic-type source_scan", // buttons "Scan now", "Show files", filter in the list row, like cleanup
        "server_state dynamic-type source_content",
        "server_state dynamic-type source_filter",
        // files of the source expanded: the rows file:… without finding; otherwise the same kinds as server_state
        "server_state_files contrast -",     // like server_state; "Load" and the load row at the top under the navigation bar while scrolling (failed)
        "server_state_files dynamic-type -", // like server_state
        "server_state_files text-cropped -", // backup section footer (system text, the app does not truncate); only reported when expanded
        "server_state_files dynamic-type source_scan",
        "server_state_files dynamic-type source_content",
        "server_state_files dynamic-type source_filter",
        "server_state_files dynamic-type source_more",
    ]

    override func setUp() async throws {
        continueAfterFailure = true
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Opens the element via the app's control API (like navigate activate): a tap does not reliably hit tiles
    /// below the screen, and this way the path does not depend on layout or language.
    func enterText(_ app: XCUIApplication, _ id: String) { navigate(["activate": id]) }

    /// navigate of the control API (POST /view), e.g. `["title_id": "tit-2005"]`
    func navigate(_ input: [String: String]) {
        let id = input.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
        var r = URLRequest(url: URL(string: "http://127.0.0.1:47883/api/v2/view")!)
        r.httpMethod = "POST"
        r.setValue("Bearer audit", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: input)
        let done = expectation(description: id)
        var status = 0
        URLSession.shared.dataTask(with: r) { _, a, _ in status = (a as? HTTPURLResponse)?.statusCode ?? 0; done.fulfill() }.resume()
        wait(for: [done], timeout: 30) // after a long suite screen=jobs (GET /jobs) waited more than 15 s
        XCTAssertEqual(status, 200, "view \(id)")
    }

    /// `details` of an element of the current view (GET /view of the control API)
    func viewDetails(_ elementID: String) -> String? {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:47883/api/v2/view")!)
        r.setValue("Bearer audit", forHTTPHeaderField: "Authorization")
        let done = expectation(description: "read view")
        nonisolated(unsafe) var details: String?
        URLSession.shared.dataTask(with: r) { d, _, _ in
            let o = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let e = (o?["elements"] as? [[String: Any]])?.first { $0["id"] as? String == elementID }
            details = e?["details"] as? String
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 15)
        return details
    }

    /// Audits the current view. The system audit reports something different on every run, partly without an element, even
    /// for the same picture (runs of 23.12.2026): a new finding counts only when a second audit reports it as well.
    func check(_ app: XCUIApplication, _ display: String) throws {
        let new = try audit(app, display)
        guard !new.isEmpty else { return }
        let again = Set(try audit(app, display).map(\.key))
        for f in new {
            if again.contains(f.key) { open.append(f.text) } else { print("AUDIT \(display): not confirmed: \(f.text)") }
        }
    }

    private func audit(_ app: XCUIApplication, _ display: String) throws -> [(key: String, text: String)] {
        Thread.sleep(forTimeInterval: 1.5)
        var n = 0
        var new: [(key: String, text: String)] = []
        try app.performAccessibilityAudit { issue in
            n += 1
            let id = issue.element?.identifier ?? ""
            let text = issue.element?.label ?? ""
            let kind = Self.name(issue.auditType)
            let frame = issue.element.map { e in "\(Int(e.frame.minX)),\(Int(e.frame.minY)) \(Int(e.frame.width))x\(Int(e.frame.height)) \(e.elementType.rawValue)" } ?? "-"
            print("AUDIT \(display) | \(kind) | \(id.isEmpty ? "-" : id) | \(text) | \(issue.compactDescription) | \(frame)")
            let key = "\(display) \(kind) \(id.split(separator: ":").first.map(String.init) ?? "-")"
            if !Self.known.contains(key) { new.append((key, "\(display) \(kind) \(id) \(text)")) }
            return true
        }
        print("AUDIT \(display): \(n) findings")
        return new
    }

    static func name(_ t: XCUIAccessibilityAuditType) -> String {
        switch t {
        case .contrast: "contrast"
        case .elementDetection: "element"
        case .hitRegion: "hit_area"
        case .sufficientElementDescription: "description"
        case .dynamicType: "dynamic-type"
        case .textClipped: "text-cropped"
        case .trait: "property"
        default: "art-\(t.rawValue)"
        }
    }

    func testAudit() throws {
        guard let server = env["CINEVIA_SERVER"], let token = env["CINEVIA_TOKEN"] else { throw XCTSkip("CINEVIA_SERVER or token missing") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", token, "-control-port", "47883", "-control-token", "audit"]
            + (env["CINEVIA_PIN"].map { ["-server-pin", $0] } ?? [])
        app.launch()
        // any tile: the series looked for may be below the screen (lazy), activating works anyway
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'series:' OR identifier BEGINSWITH 'title:'"))
            .firstMatch.waitForExistence(timeout: 30), "Library")
        try check(app, "library")

        // Series and episode: CINEVIA_SERIES/_EPISODE, otherwise the library's first series and its first episode (Pi: Akte X,
        // demo server: Die Sternwarte von Oedmark), without fixed identifiers
        let seriesTile = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'series:'")).firstMatch
        let series = env["CINEVIA_SERIES"] ?? (seriesTile.waitForExistence(timeout: 10) ? String(seriesTile.identifier.dropFirst("series:".count)) : "")
        XCTAssertFalse(series.isEmpty, "Series in the library")
        enterText(app, "series:\(series)")
        let episodeRow = env["CINEVIA_EPISODE"].map { element(app, "episode:\($0)") }
            ?? app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'episode:'")).firstMatch
        XCTAssertTrue(episodeRow.waitForExistence(timeout: 15), "Series")
        let episode = String(episodeRow.identifier.dropFirst("episode:".count))
        try check(app, "series")

        enterText(app, "episode:\(episode)")
        // versions (abspielen:) or, for a DVD without a converted version, the card (umwandeln)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'play:' OR identifier == 'convert'")).firstMatch
            .waitForExistence(timeout: 15), "Detail page")
        try check(app, "detail")

        // Settings: via the control bar of the first page
        while app.navigationBars.buttons.element(boundBy: 0).exists, !element(app, "settings").isHittable {
            app.navigationBars.buttons.element(boundBy: 0).tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        if element(app, "settings").exists {
            element(app, "settings").tap()
            // The list creates rows only when they become visible (since "Match Frame Rate" the home page setting is further down)
            XCTAssertTrue(element(app, "app.next_episode").waitForExistence(timeout: 5) || element(app, "app.frame_rate_adjust").exists,
                          "Settings")
            for _ in 0..<4 where !element(app, "app.home").exists {
                app.swipeUp()
                Thread.sleep(forTimeInterval: 0.4)
            }
            XCTAssertTrue(element(app, "app.home").waitForExistence(timeout: 5), "Settings")
            try check(app, "settings")
        }
        XCTAssertTrue(open.isEmpty, "New findings:\n" + open.joined(separator: "\n"))
    }

    /// The views for metadata, filter and age rating against the demo server (made-up metadata):
    /// filter bar, detail page with all fields, series with episode texts, locked detail page (FSK 18 with limit 16),
    /// age rating settings page before and after the PIN.
    ///
    ///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test … -only-testing:Cinevia-iOS-UITests/AccessibilityTests
    /// New views of engine session 9 against the demo server (two profiles): "Who's watching?" card and the
    /// settings with the profile row.
    func testAuditProfiles() throws {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo",
                               "-control-port", "47883", "-control-token", "audit", "-profile-picker", "on"]
        app.launch()
        XCTAssertTrue(element(app, "profile_picker").waitForExistence(timeout: 30), "Who's watching? card")
        XCTAssertTrue(element(app, "profile:pro-2").waitForExistence(timeout: 5))
        try check(app, "profile_picker")
        element(app, "profile:pro-1").tap()
        XCTAssertTrue(element(app, "profile_picker").waitForNonExistence(timeout: 8), "Card closed")
        navigate(["screen": "settings"])
        XCTAssertTrue(element(app, "profile_switch").waitForExistence(timeout: 8), "Settings with profile row")
        try check(app, "settings")
        XCTAssertTrue(open.isEmpty, "New findings:\n" + open.joined(separator: "\n"))
    }

    func testAuditMetadataAndAgeRating() throws {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo",
                               "-control-port", "47883", "-control-token", "audit",
                               "-app.age_rating", "16", "-age-rating-pin", "4711"]
        app.launch()
        XCTAssertTrue(element(app, "genre:all").waitForExistence(timeout: 30), "Filter bar")
        enterText(app, "genre:crime")
        // Krimi with limit 16: only Hafenamt (Faehre is FSK 18)
        XCTAssertTrue(element(app, "series:ser-n-hafenamt-lindholm").waitForExistence(timeout: 10), "Crime filtered")
        try check(app, "filter")
        enterText(app, "genre:crime")

        navigate(["title_id": "tit-2002"])
        XCTAssertTrue(element(app, "meta:fsk").waitForExistence(timeout: 15), "Detail page with metadata")
        for k in ["header", "genres", "original_title", "content", "description", "director", "cast"] {
            let e = element(app, "meta:\(k)")
            // New detail page (Engine 51): genres are in meta:kopf, not every title has every field
            guard e.exists else { continue }
            print("FRAME meta:\(k) \(e.frame) \(e.label.count) characters")
        }
        try check(app, "metadata")

        navigate(["screen": "library"])
        enterText(app, "series:ser-n-hafenamt-lindholm")
        XCTAssertTrue(element(app, "episode_text:tit-2101").waitForExistence(timeout: 15), "Series with episode texts")
        try check(app, "series")

        navigate(["title_id": "tit-2005"])
        XCTAssertTrue(element(app, "locked").waitForExistence(timeout: 15), "FSK 18 locked with limit 16")
        try check(app, "locked")

        navigate(["screen": "settings"])
        XCTAssertTrue(element(app, "profile_switch").waitForExistence(timeout: 10) || element(app, "app.home").exists, "Settings")
        // With profiles (demo server) the profile row is at the top; the age rating is then below the screen
        for _ in 0..<6 where !element(app, "age_rating_change").isHittable {
            app.swipeUp()
            Thread.sleep(forTimeInterval: 0.4)
        }
        XCTAssertTrue(element(app, "age_rating_change").waitForExistence(timeout: 10), "Settings: age rating")
        // deliberately not activatable in the control API (PIN there via set_age_rating)
        element(app, "age_rating_change").tap()
        let pin = element(app, "rating_pin")
        XCTAssertTrue(pin.waitForExistence(timeout: 10), "PIN prompt")
        // Input and choice after the PIN are checked by MetadatenTests.testAgeRating (after the audit the secure field
        // no longer accepts keyboard focus in the simulator)
        try check(app, "age_rating")
        XCTAssertTrue(open.isEmpty, "New findings:\n" + open.joined(separator: "\n"))
    }

    /// Settings > Server Status against a real server from 0.2.0 (task Engine 12, item 2), such as a locally built one
    /// from the submodule with one source and an orphaned sidecar (file deleted, `.library.json` stays).
    /// Audit of the page, then clean up like a person: preview, clean up, confirm; afterwards no orphaned sidecar
    /// left. Never against the Pi (moves files on the server):
    ///
    ///     TEST_RUNNER_CINEVIA_SERVER_PAGE=http://127.0.0.1:8798 TEST_RUNNER_CINEVIA_SERVER_PAGE_TOKEN=<pflegen,verwalten> \
    ///       xcodebuild test … -only-testing:Cinevia-iOS-UITests/AccessibilityTests/testAuditServerPage
    func testAuditServerPage() throws {
        guard let server = env["CINEVIA_SERVER_PAGE"], let token = env["CINEVIA_SERVER_PAGE_TOKEN"] else {
            throw XCTSkip("CINEVIA_SERVER_PAGE/_TOKEN missing (real server from 0.2.0, not the Pi)")
        }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", token, "-setup-hints", "off",
                               "-control-port", "47883", "-control-token", "audit"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'"))
            .firstMatch.waitForExistence(timeout: 30), "Library")
        navigate(["screen": "settings"])
        XCTAssertTrue(element(app, "over_app_version").waitForExistence(timeout: 10) || {
            let u = element(app, "over_app_version")
            for _ in 0..<8 where !u.exists { app.swipeUp(); Thread.sleep(forTimeInterval: 0.5) }
            return u.exists
        }(), "About with the app version")
        navigate(["screen": "server_state"])
        XCTAssertTrue(element(app, "server_version").waitForExistence(timeout: 15), "Server status")
        XCTAssertTrue(element(app, "backup_daily").waitForExistence(timeout: 10), "Backup (verwalten permission)")
        try check(app, "server_state")
        // Files of the source (verwalten permission): check expanded with filter and rows, then collapse again
        let files = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'source_content:'")).firstMatch
        for _ in 0..<6 where !(files.exists && files.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.6) }
        if files.exists {
            let q = String(files.identifier.dropFirst("source_content:".count))
            files.tap()
            XCTAssertTrue(element(app, "file:\(q):1").waitForExistence(timeout: 15), "first file")
            try check(app, "server_state_files")
            element(app, "source_content:" + q).tap()
            for _ in 0..<6 { app.swipeDown(); Thread.sleep(forTimeInterval: 0.3) }
        }
        let preview = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'cleanup_preview:'")).firstMatch
        for _ in 0..<6 where !(preview.exists && preview.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.6) }
        guard preview.exists else {
            print("SERVERPAGE no orphaned sidecar on the server, clean-up not checked")
            XCTAssertTrue(open.isEmpty, "New findings:\n" + open.joined(separator: "\n"))
            return
        }
        let source = String(preview.identifier.dropFirst("cleanup_preview:".count))
        preview.tap()
        let buttonNode = element(app, "cleanup:" + source)
        XCTAssertTrue(buttonNode.waitForExistence(timeout: 15), "Clean up after the preview")
        print("SERVERPAGE preview: \(element(app, "cleanup_text:" + source).label)")
        try check(app, "server_state")
        buttonNode.tap()
        let yes = element(app, "cleanup_confirm")
        XCTAssertTrue(yes.waitForExistence(timeout: 10), "Confirmation")
        yes.tap()
        let method = NSPredicate(format: "exists == false")
        let e = expectation(for: method, evaluatedWith: element(app, "orphaned:" + source))
        wait(for: [e], timeout: 30)
        print("SERVERPAGE after clean-up: \(element(app, "source:" + source).label)")
        XCTAssertTrue(open.isEmpty, "New findings:\n" + open.joined(separator: "\n"))
    }

    /// "Convert DVD" card and job list against scripts/convert-mock.py (tit-2005 is a DVD there):
    /// card with button, card with job (position 2, held), Settings > Jobs with the DVDs to convert,
    /// series view with "Convert season for this device", queue, converter settings and the sheet
    /// "Convert All DVDs".
    ///
    ///     TEST_RUNNER_CINEVIA_TRANSCODE=http://127.0.0.1:8795 xcodebuild test … -only-testing:Cinevia-iOS-UITests/AccessibilityTests/testAuditUmwandeln
    func testAuditTranscode() throws {
        guard let server = env["CINEVIA_TRANSCODE"] else { throw XCTSkip("CINEVIA_TRANSCODE missing (convert-mock)") }
        var r = URLRequest(url: URL(string: "\(server)/mock/reset?hold=1")!)
        r.httpMethod = "POST"
        let back = expectation(description: "reset")
        URLSession.shared.dataTask(with: r) { _, _, _ in back.fulfill() }.resume()
        wait(for: [back], timeout: 10)
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", "demo", "-setup-hints", "off",
                               "-control-port", "47883", "-control-token", "audit"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:'"))
            .firstMatch.waitForExistence(timeout: 30), "Library")
        navigate(["title_id": "tit-2005"])
        // The card is below the detail page header (Engine 51): scroll until its button is visible
        let buttonNode = element(app, "transcode_create")
        for _ in 0..<8 where !(buttonNode.exists && buttonNode.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.8) }
        XCTAssertTrue(element(app, "transcode_create").waitForExistence(timeout: 10), "Card with button")
        try check(app, "convert")
        // The audit scrolls the list; the cell with the button may be off screen afterwards
        for _ in 0..<8 where !(buttonNode.exists && buttonNode.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.8) }
        for _ in 0..<8 where !(buttonNode.exists && buttonNode.isHittable) { app.swipeDown(); Thread.sleep(forTimeInterval: 0.8) }
        buttonNode.tap()
        XCTAssertTrue(element(app, "transcode_state").waitForExistence(timeout: 10), "Card with job")
        try check(app, "transcode-job")
        navigate(["screen": "jobs"])
        XCTAssertTrue(element(app, "to_transcode").waitForExistence(timeout: 10), "Section DVDs to convert")
        try check(app, "jobs")
        // Queue and converter settings (below the DVDs) and the "Convert All DVDs" sheet (preview)
        let settings = element(app, "transcoder_order")
        for _ in 0..<6 where !(settings.exists && settings.isHittable) { app.swipeUp(); Thread.sleep(forTimeInterval: 0.6) }
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "Converter settings")
        // The job list is below the settings (identifier depends on the mock's run)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'job:'")).firstMatch
            .waitForExistence(timeout: 10), "Job list")
        try check(app, "jobs-transcoder")
        navigate(["activate": "dvds_enqueue"])
        XCTAssertTrue(element(app, "enqueue_line:1").waitForExistence(timeout: 15), "Preview all DVDs")
        try check(app, "enqueue")
        navigate(["activate": "enqueue_cancel"])
        // Series view with "Convert season for this device" (episode DVDs of the mock: Hafenamt Lindholm S1)
        navigate(["screen": "library", "search": "Hafenamt"])
        XCTAssertTrue(element(app, "series:ser-n-hafenamt-lindholm").waitForExistence(timeout: 20), "Series")
        navigate(["activate": "series:ser-n-hafenamt-lindholm"])
        XCTAssertTrue(element(app, "season_transcode:1").waitForExistence(timeout: 20), "Convert season button")
        try check(app, "series")
        // Unavailable titles (Engine 11): detail page with reason and Settings > Not playable
        mock(server, "/mock/gone", ["title_id": "tit-2001", "reason": "disc_image_missing"])
        mock(server, "/mock/gone", ["title_id": "tit-2003", "reason": "being_copied"])
        navigate(["screen": "library", "title_id": "tit-2001"])
        XCTAssertTrue(element(app, "not_available").waitForExistence(timeout: 15), "Detail page with reason")
        XCTAssertEqual(viewDetails("not_available"), "disc_image_missing", "Reason also when opened directly")
        try check(app, "not-available")
        navigate(["screen": "not_playable"])
        XCTAssertTrue(element(app, "not_playable:tit-2001").waitForExistence(timeout: 15), "Not playable list")
        try check(app, "not-playable")
        mock(server, "/mock/back", [:])
        XCTAssertTrue(open.isEmpty, "New findings:\n" + open.joined(separator: "\n"))
    }

    /// POST to the convert mock (without login), waits for the answer
    private func mock(_ server: String, _ path: String, _ body: [String: String]) {
        var r = URLRequest(url: URL(string: server + path)!)
        r.httpMethod = "POST"
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { _, _, _ in done.fulfill() }.resume()
        wait(for: [done], timeout: 10)
    }
}

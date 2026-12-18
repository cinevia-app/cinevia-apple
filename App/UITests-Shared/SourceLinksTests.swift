import XCTest

/// Settings > Server Status > Sources: links of the source (`Source.links`, server from 1d90169; task Engine 41,
/// item 1). The source header shows the count ("4 links, 2 not followed"), "Show links" expands one row per link:
/// path → target, kind · followed or why not. A reason the app does not know is shown with its code.
/// Plus `Source.not_readable` (server session 65): count and a note on the permissions below the source header.
/// Against `scripts/image-sources-mock.py` (the demo server reports no links); read-only.
///
///     scripts/demo-server.sh --background
///     scripts/image-sources-mock.py &
///     TEST_RUNNER_CINEVIA_FRAMES=http://127.0.0.1:8792 xcodebuild test … -only-testing:Cinevia-tvOS-UITests/SourceLinksTests
@MainActor
final class SourceLinksTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47897
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 60)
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
        XCTFail("Control API unreachable: \(last)")
        return [:]
    }

    /// Rows off screen are not in the tree: swipe or go down with the remote
    func find(_ app: XCUIApplication, _ id: String, timeout: Double = 15) -> Bool {
        let e = element(app, id)
        if e.waitForExistence(timeout: timeout / 3) { return true }
        #if os(iOS)
        for _ in 0..<8 where !e.exists {
            app.swipeUp(velocity: .slow)
            if e.waitForExistence(timeout: 1.5) { return true }
        }
        #elseif os(tvOS)
        for _ in 0..<25 where !e.exists {
            XCUIRemote.shared.press(.down)
            if e.waitForExistence(timeout: 1) { return true }
        }
        #endif
        return e.waitForExistence(timeout: timeout / 3)
    }

    func source() async throws -> [String: Any] {
        let l = try await control("GET", "/server/sources")["items"] as? [[String: Any]] ?? []
        return l.first { ($0["links"] as? [[String: Any]])?.isEmpty == false } ?? [:]
    }

    func elements() async throws -> [[String: Any]] {
        try await control("GET", "/view")["elements"] as? [[String: Any]] ?? []
    }

    func testSourceLinks() async throws {
        guard let server = env["CINEVIA_FRAMES"] else { throw XCTSkip("CINEVIA_FRAMES missing (image-sources-mock.py)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", server, "-server-token", "demo", "-setup-hints", "off",
                               "-control-port", String(port), "-control-token", token]
        app.launch()
        var display = ""
        for _ in 0..<60 where display != "library" {
            try await Task.sleep(for: .seconds(0.5))
            display = try await control("GET", "/view")["screen"] as? String ?? ""
        }
        XCTAssertEqual(display, "library")
        try await control("POST", "/view", ["screen": "server_state"])

        // Numbers: list_sources reports all links, even when the list is collapsed
        var q: [String: Any] = [:]
        for _ in 0..<40 where q.isEmpty {
            q = try await source()
            if q.isEmpty { try await Task.sleep(for: .seconds(0.5)) }
        }
        let id = try XCTUnwrap(q["id"] as? String, "a source with links in sources_read")
        let links = q["links"] as? [[String: Any]] ?? []
        XCTAssertEqual(links.count, 4, "\(q)")
        XCTAssertEqual(q["links_text"] as? String, "4 links, 2 not followed")
        XCTAssertEqual(q["links_not_followed"] as? Int, 2)
        XCTAssertEqual(q["links_open"] as? Bool, false)
        XCTAssertEqual(links[0]["text"] as? String, "Folder · followed", "\(links[0])")
        XCTAssertEqual(links[0]["target"] as? String, "/media/raid2/series-archive")
        XCTAssertEqual(links[1]["text"] as? String, "File · followed", "\(links[1])")
        XCTAssertEqual(links[2]["text"] as? String, "Folder · not followed: Target missing", "\(links[2])")
        XCTAssertEqual(links[2]["reason"] as? String, "target_missing")
        XCTAssertEqual(links[3]["text"] as? String, "Folder · not followed: future_reason", "unknown reason with its code")
        // Unreadable files (server session 65, `Source.not_readable`; the mock reports 143 like the Pi in run 59)
        XCTAssertEqual(q["unreadable"] as? Int, 143, "\(q)")
        let unreadable = "143 files cannot be read by the server: the service needs read access to every file (operating guide, “Permissions of sources”)."
        XCTAssertEqual(q["not_readable_text"] as? String, unreadable)

        // On screen: source header with the count, the button, no rows yet
        var e = try await elements()
        XCTAssertEqual(e.first { $0["id"] as? String == "links:\(id)" }?["text"] as? String, "4 links, 2 not followed")
        XCTAssertEqual(e.first { $0["id"] as? String == "source_links:\(id)" }?["text"] as? String, "Show links")
        XCTAssertNil(e.first { $0["id"] as? String == "link:\(id):1" })
        XCTAssertTrue(find(app, "source_links:\(id)"), "Show links button")
        let header = element(app, "source:\(id)")
        if header.exists { XCTAssertTrue(header.label.contains("4 links, 2 not followed"), header.label) }
        XCTAssertEqual(e.first { $0["id"] as? String == "unreadable:\(id)" }?["text"] as? String, unreadable)
        if header.exists { XCTAssertTrue(header.label.contains("143 files cannot be read by the server"), header.label) }

        // Expand like a click
        #if os(iOS)
        element(app, "source_links:\(id)").tap()
        #else
        try await control("POST", "/view", ["activate": "source_links:\(id)"])
        #endif
        var open = false
        for _ in 0..<20 where !open {
            open = try await source()["links_open"] as? Bool == true
            if !open { try await Task.sleep(for: .seconds(0.5)) }
        }
        XCTAssertTrue(open, "links_offen after expanding")
        e = try await elements()
        XCTAssertEqual(e.first { $0["id"] as? String == "source_links:\(id)" }?["text"] as? String, "Hide links")
        let first = try XCTUnwrap(e.first { $0["id"] as? String == "link:\(id):1" }, "Row of the first link")
        XCTAssertEqual(first["text"] as? String, "series-archive → /media/raid2/series-archive")
        XCTAssertEqual(first["details"] as? String, "Folder · followed")
        XCTAssertEqual(e.first { $0["id"] as? String == "link:\(id):3" }?["details"] as? String, "Folder · not followed: Target missing")
        XCTAssertTrue(find(app, "link:\(id):3"), "Row of the link without target on screen")
        let line = element(app, "link:\(id):3").label
        XCTAssertTrue(line.contains("old → ../disk-gone/old") && line.contains("Target missing"), line)
        print("LINKS \(id): \(q["links_text"] ?? "") | \(line)")

        // Collapse via the control API
        try await control("POST", "/view", ["activate": "source_links:\(id)"])
        let opened = try await source()["links_open"] as? Bool
        XCTAssertEqual(opened, false)
        let following = try await elements()
        XCTAssertNil(following.first { $0["id"] as? String == "link:\(id):1" }, "Rows gone again")

        #if os(tvOS)
        // Focus request of the control API on the button: the page scrolls there, the focus engine is there afterwards
        // (finding 21: without scrolling the focus stayed at the top on "Back Up Daily", although get_view named the button)
        try await control("POST", "/view", ["focus": "backup_daily"])
        try await control("POST", "/view", ["activate": "source_links:\(id)"])
        try await control("POST", "/view", ["focus": "source_links:\(id)"])
        // On tvOS the focused element is the button itself, without identifier (the row carries it): by the label
        let focusedElement = app.descendants(matching: .any).element(matching: NSPredicate(format: "hasFocus == true"))
        var focusedRect = false
        for _ in 0..<10 where !focusedRect {
            focusedRect = focusedElement.exists && (focusedElement.label == "Links ausblenden" || focusedElement.label == "Hide links"
                                              || focusedElement.identifier == "source_links:\(id)")
            if !focusedRect { try await Task.sleep(for: .seconds(0.5)) }
        }
        print("LINKS focus: \(focusedElement.exists ? focusedElement.label : "-")")
        XCTAssertTrue(focusedRect, "Focus engine is on Hide links")
        XCTAssertTrue(element(app, "link:\(id):4").exists, "last link row created (page scrolled)")
        try await control("POST", "/view", ["activate": "source_links:\(id)"])
        #endif
    }
}

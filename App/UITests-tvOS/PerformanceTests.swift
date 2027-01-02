import XCTest

/// Settings > Performance against a real server (not the demo server, which has no performance check):
///
///     scripts/performance/ui-test.sh
@MainActor
final class PerformanceTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.label))"
    }

    /// Focus moves down until the element with this identifier has it
    private func moveDown(_ app: XCUIApplication, to id: String, _ most: Int = 30) -> Bool {
        var way: [String] = []
        for _ in 0..<most {
            let f = focus(app)
            if f == id { return true }
            way.append(f)
            XCUIRemote.shared.press(.down)
            Thread.sleep(forTimeInterval: 0.4)
        }
        print("WAY to \(id): \(way)")
        return false
    }

    /// The app's control interface; tries until the app is up and connected
    private func control(_ path: String, _ body: String) throws {
        var r = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:8791/api/v2" + path)))
        r.httpMethod = "POST"
        r.httpBody = Data(body.utf8)
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        nonisolated(unsafe) var status = 0
        for _ in 0..<30 {
            let done = expectation(description: path)
            URLSession.shared.dataTask(with: r) { _, a, _ in status = (a as? HTTPURLResponse)?.statusCode ?? 0; done.fulfill() }.resume()
            wait(for: [done], timeout: 70)
            if status == 200 { return }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTFail("\(path): \(status)")
    }

    private func fetch(_ u: URL, _ token: String? = nil) -> Data? {
        nonisolated(unsafe) var out: Data?
        let done = expectation(description: u.path)
        var r = URLRequest(url: u, timeoutInterval: 8)
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        URLSession(configuration: .ephemeral).dataTask(with: r) { d, a, _ in if (a as? HTTPURLResponse)?.statusCode == 200 { out = d }; done.fulfill() }.resume()
        wait(for: [done], timeout: 12)
        return out
    }

    private func newLink(_ old: URL?) -> URL? {
        for _ in 0..<40 {
            if let d = fetch(URL(string: "http://127.0.0.1:8791/api/v2/view")!, "t"), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let e = (j["elements"] as? [[String: Any]])?.first(where: { $0["id"] as? String == "performance_export_link" }),
               let u = (e["text"] as? String).flatMap(URL.init(string:)), u != old { return u }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    func testCheckNamesResultAndKeepsIt() throws {
        guard let s = env["CINEVIA_SERVER"], let t = env["CINEVIA_TOKEN"] else { throw XCTSkip("CINEVIA_SERVER/_TOKEN missing") }
        // The mock server of scripts/ui-environment.sh has no performance check, and its mocks occupy the control port used here
        guard fetch(URL(string: s + "/api/v2/performance/machine")!, t) != nil else { throw XCTSkip("needs a server with the performance check") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "start", "-server", s, "-server-token", t, "-setup-hints", "off", "-control-port", "8791", "-control-token", "t"]
            + (env["CINEVIA_LANGUAGE"].map { ["-AppleLanguages", "(\($0))", "-AppleLocale", "de_DE"] } ?? [])
        app.launch()
        try control("/view", #"{"screen":"settings"}"#)
        XCTAssertTrue(element(app, "server_state_open").waitForExistence(timeout: 30), "Settings with a paired server")
        XCTAssertTrue(moveDown(app, to: "performance_open"), "Entry in the settings")
        shot("settings")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(element(app, "performance_start").waitForExistence(timeout: 10))
        XCTAssertTrue(moveDown(app, to: "performance_start", 5))
        shot("start")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(element(app, "performance_state").waitForExistence(timeout: 5), "Progress")
        Thread.sleep(forTimeInterval: 8)
        shot("running")
        let result = element(app, "performance_result")
        XCTAssertTrue(result.waitForExistence(timeout: 90), "Result")
        print("RESULT \(result.label)")
        Thread.sleep(forTimeInterval: 1)
        shot("result")
        for k in ["dvd", "bluray", "uhd"] { print("PLAYS \(element(app, "performance_playable:\(k)").label)") }
        Thread.sleep(forTimeInterval: 1)
        shot("result-top")
        XCTAssertTrue(moveDown(app, to: "performance_details"))
        shot("measured")
        XCUIRemote.shared.press(.up)
        Thread.sleep(forTimeInterval: 1)
        shot("focused-card")
        XCTAssertTrue(moveDown(app, to: "performance_details"))
        XCUIRemote.shared.press(.select)
        Thread.sleep(forTimeInterval: 1)
        XCUIRemote.shared.press(.down)
        Thread.sleep(forTimeInterval: 1)
        shot("details")
        XCTAssertTrue(moveDown(app, to: "performance_trend"), "Earlier checks as a curve")
        Thread.sleep(forTimeInterval: 1)
        shot("history")
        XCTAssertTrue(moveDown(app, to: "performance_delete", 80), "History below the result")
        shot("history-end")
        let reports = ServerData(server: s, token: t).items("/performance/reports?limit=5")
        XCTAssertEqual(reports.first?["kind"] as? String, "check", "Stored on the server")
        XCTAssertGreaterThan(((reports.first?["check"] as? [String: Any])?["network"] as? [String: Any]).flatMap { $0["per_second_mbit"] as? [Double] }?.count ?? 0, 8, "Curve kept")

        // Export: the files come over the link in the QR code, and only while the page is open
        try control("/view", #"{"activate":"performance_export"}"#)
        let code = element(app, "performance_qr").waitForExistence(timeout: 20)
        Thread.sleep(forTimeInterval: 1)
        shot("export")
        XCTAssertTrue(code, "QR code")
        XCUIRemote.shared.press(.select)
        var last: URL?
        for scope in ["all", "playbacks", "shown"] {
            try control("/view", "{\"activate\":\"performance_scope:\(scope)\"}")
            let link = try XCTUnwrap(newLink(last), scope)
            if let last { XCTAssertNil(fetch(last), "The old address is closed") }
            last = link
            let page = String(decoding: try XCTUnwrap(fetch(link)), as: UTF8.self)
            let names = page.components(separatedBy: "href=\"").dropFirst().map { String($0.prefix { $0 != "\"" }) }
            XCTAssertEqual(names.count, 8, page)
            for n in names {
                let d = try XCTUnwrap(fetch(link.appendingPathComponent(n)), n)
                XCTAssertGreaterThan(d.count, 200, n)
                if let out = env["CINEVIA_OUT"] {
                    let f = URL(fileURLWithPath: out).appendingPathComponent(scope)
                    try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
                    try d.write(to: f.appendingPathComponent(n))
                }
            }
        }
        shot("export-all")
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(element(app, "performance_start").waitForExistence(timeout: 10), "Back on the result")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertNil(fetch(try XCTUnwrap(last)), "Closed with the page")
        // Back leads to the settings, not out of the app
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(element(app, "performance_open").waitForExistence(timeout: 5))
    }

    /// A film over a line that gets too slow in the middle of it: its stalls arrive on the server, with the line as the cause
    func testStallsAreLoggedWithTheirCause() throws {
        guard let s = env["CINEVIA_SERVER"], let slow = env["CINEVIA_SLOW"], let t = env["CINEVIA_TOKEN"] else { throw XCTSkip("CINEVIA_SLOW missing") }
        let server = ServerData(server: s, token: t)
        let titles = server.items("/titles?limit=20")
        let film = try XCTUnwrap(titles.first { ($0["title"] as? String) == "Film" }?["id"] as? String, "\(titles)")
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", slow, "-server-token", t, "-setup-hints", "off", "-control-port", "8791", "-control-token", "t"]
        app.launch()
        try control("/playback", "{\"title_id\":\"\(film)\"}")
        Thread.sleep(forTimeInterval: 18)
        shot("slow-line")
        try control("/commands", #"{"command":"stop"}"#)
        var log: [String: Any]?
        for _ in 0..<15 where log == nil {
            Thread.sleep(forTimeInterval: 1)
            log = server.items("/performance/reports?kind=playback&limit=5").compactMap { $0["playback"] as? [String: Any] }
                .first { ($0["seconds"] as? Double ?? 0) < 1000 }   // not one of the earlier ones from history.py
        }
        print("LOG \(log ?? [:])")
        let stalls = try XCTUnwrap(log, "Playback log on the server")["stalls"] as? [[String: Any]] ?? []
        XCTAssertFalse(stalls.isEmpty, "Stalls noted")
        XCTAssertTrue(stalls.contains { ["network", "wifi"].contains($0["cause"] as? String ?? "") }, "The line is the cause")
    }
}

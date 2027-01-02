import XCTest

/// Profiles against the demo server (two demo profiles: Familie, Kinder up to FSK 12): "Who's watching?" card at launch
/// with focus on the active profile, switching with the remote (the library then shows fewer titles, Top Shelf is called
/// "Continue Watching · Kinder", a title above FSK 12 cannot be played), Menu keeps the profile, switching back via the
/// settings. At the end Familie is active again (the choice applies on the server for the token).
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test … -only-testing:Cinevia-tvOS-UITests/ProfileTests
@MainActor
final class ProfileTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_903

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.label))"
    }

    func request(_ base: String, _ path: String, token: String, method: String = "GET", body: String? = nil, api: String = "/api/v2") throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: base + api + path)!, timeoutInterval: 15)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body { r.httpBody = Data(body.utf8); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        var data: Data?
        var status = 0
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { d, a, _ in data = d; status = (a as? HTTPURLResponse)?.statusCode ?? 0; done.fulfill() }.resume()
        wait(for: [done], timeout: 20)
        return (status, data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
    }

    func app(_ path: String, method: String = "GET", body: String? = nil) throws -> (Int, [String: Any]) {
        try request("http://127.0.0.1:\(port)", path, token: "t", method: method, body: body, api: "/api/v2")
    }

    func tiles() throws -> Int {
        let e = try app("/view").1["elements"] as? [[String: Any]] ?? []
        return e.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") }.count
    }

    func active() throws -> String { try app("/profile").1["active"] as? String ?? "-" }

    func testWhoIsWatching() throws {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (scripts/demo-server.sh)") }
        // Initial state on the server: Familie
        let (st, _) = try request(demo, "/me", token: "demo", method: "PATCH", body: #"{"profile_id":"pro-1"}"#)
        XCTAssertEqual(st, 200, "Server back to Familie")
        let a = XCUIApplication()
        a.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", "demo", "-setup-hints", "off",
                             "-control-port", String(port), "-control-token", "t", "-profile-picker", "on"]
        a.launch()
        XCTAssertTrue(element(a, "profile_picker").waitForExistence(timeout: 20), "Who's watching? card")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(focus(a), "profile:pro-1", "Focus on the active profile")
        XCTAssertEqual(try app("/view").1["screen"] as? String, "profile_picker")

        // Menu: card closed, Familie stays
        remote.press(.menu)
        XCTAssertTrue(element(a, "profile_picker").waitForNonExistence(timeout: 5), "Menu closes the card")
        XCTAssertEqual(try active(), "pro-1")
        Thread.sleep(forTimeInterval: 2)
        let family = try tiles()

        // Via the settings to the card, right to Kinder, select
        _ = try app("/view", method: "POST", body: #"{"screen":"settings"}"#)
        XCTAssertTrue(element(a, "profile_switch").waitForExistence(timeout: 5), "Settings: switch profile")
        XCTAssertTrue(element(a, "profile_active").exists)
        _ = try app("/view", method: "POST", body: #"{"activate":"profile_switch"}"#)
        XCTAssertTrue(element(a, "profile_picker").waitForExistence(timeout: 5), "Card from the settings")
        Thread.sleep(forTimeInterval: 1)
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(focus(a), "profile:pro-2", "right: Kinder")
        remote.press(.select)
        XCTAssertTrue(element(a, "profile_picker").waitForNonExistence(timeout: 8), "Card closed after the choice")
        XCTAssertEqual(try active(), "pro-2", "Kinder active")
        Thread.sleep(forTimeInterval: 3)
        let children = try tiles()
        print("PROFILE tiles Familie \(family), Kinder \(children)")
        XCTAssertLessThan(children, family, "Kinder sees fewer titles")
        XCTAssertGreaterThan(children, 0)
        let (topStatus, shelf) = try app("/top-shelf")
        XCTAssertEqual(topStatus, 200, "Top Shelf: \(shelf["code"] ?? "-"). Without a signature (CODE_SIGNING_ALLOWED=NO) there is no app group; ad hoc is enough")
        let top = shelf["heading"] as? String ?? ""
        print("PROFILE Top Shelf: \(top)")
        XCTAssertTrue(top.hasSuffix("Kids"), "Top Shelf with profile: \(top)")
        let (lock, failure) = try app("/playback", method: "POST", body: #"{"title_id":"tit-2004"}"#)
        print("PROFILE tit-2004 as Kinder: \(lock) \(failure["code"] ?? "-")")
        XCTAssertEqual(lock, 403)
        XCTAssertEqual(failure["code"] as? String, "age_rating")
        let approval = try app("/age-rating").1
        XCTAssertEqual(approval["profile_fsk"] as? Int, 12)

        // Back to Familie via the control API
        let (back, p) = try app("/profile", method: "PUT", body: #"{"profile_id":"pro-1"}"#)
        XCTAssertEqual(back, 200)
        XCTAssertEqual(p["active"] as? String, "pro-1")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertEqual(try tiles(), family, "Familie sees everything again")
    }

    /// Profile with PIN (the test creates it on the server and deletes it again): the card asks for the PIN, wrong PIN 403
    /// pin_wrong from the server, the right one switches
    func testProfileWithPin() throws {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (scripts/demo-server.sh)") }
        _ = try request(demo, "/me", token: "demo", method: "PATCH", body: #"{"profile_id":"pro-1"}"#)
        let (created, new) = try request(demo, "/profiles", token: "demo", method: "POST",
                                          body: ##"{"name":"Eltern","color":"#AA3355","symbol":"herz","pin":"4711"}"##)
        XCTAssertEqual(created, 201, "Test profile created")
        let id = try XCTUnwrap(new["id"] as? String)
        defer { _ = try? request(demo, "/me", token: "demo", method: "PATCH", body: #"{"profile_id":"pro-1"}"#)
                _ = try? request(demo, "/profiles/\(id)", token: "demo", method: "DELETE") }
        let a = XCUIApplication()
        a.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", "demo", "-setup-hints", "off",
                             "-control-port", String(port), "-control-token", "t", "-profile-picker", "on"]
        a.launch()
        XCTAssertTrue(element(a, "profile_picker").waitForExistence(timeout: 20), "Card")
        XCTAssertTrue(element(a, "profile:\(id)").exists, "third profile on the card")
        Thread.sleep(forTimeInterval: 1)
        for _ in 0..<2 { remote.press(.right); Thread.sleep(forTimeInterval: 0.6) }
        XCTAssertEqual(focus(a), "profile:\(id)")
        remote.press(.select)
        XCTAssertTrue(element(a, "profile_pin").waitForExistence(timeout: 5), "PIN field")
        XCTAssertEqual(try active(), "pro-1", "no switch without PIN")
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertFalse(element(a, "profile_pin").exists, "Menu closes only the PIN field")
        XCTAssertTrue(element(a, "profile_picker").exists)

        let (wrong, f) = try app("/profile", method: "PUT", body: "{\"profile_id\":\"\(id)\",\"pin\":\"0000\"}")
        print("PROFILE wrong PIN: \(wrong) \(f["code"] ?? "-") \(f["detail"] ?? "")")
        XCTAssertEqual(wrong, 403)
        XCTAssertEqual(f["code"] as? String, "pin_wrong")
        let (correct, r) = try app("/profile", method: "PUT", body: "{\"profile_id\":\"\(id)\",\"pin\":\"4711\"}")
        XCTAssertEqual(correct, 200)
        XCTAssertEqual(r["active"] as? String, id)
        XCTAssertTrue(element(a, "profile_picker").waitForNonExistence(timeout: 5), "Card closed after the switch")
    }
}

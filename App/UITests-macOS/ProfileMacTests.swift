import XCTest

/// Profiles on the Mac against the demo server: "Who's watching?" card as a sheet at launch, clicking Kinder switches
/// (library shows fewer titles), Esc closes the card without switching; Familie again at the end.
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test … -scheme Cinevia-macOS -only-testing:Cinevia-macOS-UITests/ProfileMacTests
@MainActor
final class ProfileMacTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47_904

    override func setUp() async throws {
        continueAfterFailure = false
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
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

    func app(_ path: String) throws -> [String: Any] { try request("http://127.0.0.1:\(port)", path, token: "t", api: "/api/v2").1 }

    func tiles() throws -> Int {
        let e = try app("/view")["elements"] as? [[String: Any]] ?? []
        return e.compactMap { $0["id"] as? String }.filter { $0.hasPrefix("title:") || $0.hasPrefix("series:") }.count
    }

    func testCardOnMac() throws {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (scripts/demo-server.sh)") }
        _ = try request(demo, "/me", token: "demo", method: "PATCH", body: #"{"profile_id":"pro-1"}"#)
        defer { _ = try? request(demo, "/me", token: "demo", method: "PATCH", body: #"{"profile_id":"pro-1"}"#) }
        let a = XCUIApplication()
        a.launchArguments = ["-app.home", "library", "-server", demo, "-server-token", "demo", "-setup-hints", "off",
                             "-control-port", String(port), "-control-token", "t", "-profile-picker", "on"]
        a.launch()
        a.activate()
        XCTAssertTrue(element(a, "profile:pro-1").waitForExistence(timeout: 20), "Who's watching? card")
        XCTAssertTrue(element(a, "profile:pro-2").exists)
        // Esc: card closed, Familie stays
        a.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(element(a, "profile:pro-1").waitForNonExistence(timeout: 5), "Esc closes the card")
        XCTAssertEqual(try app("/profile")["active"] as? String, "pro-1")
        Thread.sleep(forTimeInterval: 2)
        let family = try tiles()

        // Reopen (control API), click Kinder
        _ = try request("http://127.0.0.1:\(port)", "/profile", token: "t", method: "PUT", body: #"{"show_card":true}"#, api: "/api/v2")
        XCTAssertTrue(element(a, "profile:pro-2").waitForExistence(timeout: 5))
        element(a, "profile:pro-2").click()
        XCTAssertTrue(element(a, "profile:pro-2").waitForNonExistence(timeout: 8), "Card closed after the choice")
        XCTAssertEqual(try app("/profile")["active"] as? String, "pro-2")
        Thread.sleep(forTimeInterval: 3)
        let children = try tiles()
        print("PROFILE Mac: Familie \(family), Kinder \(children)")
        XCTAssertLessThan(children, family)
    }
}

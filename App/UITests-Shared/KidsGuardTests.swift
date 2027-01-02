#if !os(macOS)
import XCTest

/// What keeps a child inside: a start without the server, other servers, titles released by the parents. Needs two servers without
/// children, the first one through a forwarder that can be cut (GET /off, /on on the switch address):
///
///     TEST_RUNNER_CINEVIA_SERVER=http://… TEST_RUNNER_CINEVIA_TOKEN=… (all permissions) TEST_RUNNER_CINEVIA_SWITCH=http://…
///     TEST_RUNNER_CINEVIA_OTHER_SERVER=http://… xcodebuild test … -only-testing:<UI tests>/KidsGuardTests
///
/// The first server needs a title rated 12 and at least three without a rating.
@MainActor
final class KidsGuardTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let pin = "4711"
    /// Simulators share the Mac's ports
    #if os(tvOS)
    let port = "47905"
    #else
    let port = "47915"
    #endif
    var control: String { "http://127.0.0.1:\(port)" }
    var server = "", token = "", cut = "", other = ""

    override func setUp() async throws {
        // Stopping at the first failure blocks the run in asynchronous tests
        continueAfterFailure = true
        guard let s = env["CINEVIA_SERVER"], let t = env["CINEVIA_TOKEN"], let c = env["CINEVIA_SWITCH"], let o = env["CINEVIA_OTHER_SERVER"] else {
            throw XCTSkip("CINEVIA_SERVER, CINEVIA_TOKEN, CINEVIA_SWITCH, CINEVIA_OTHER_SERVER missing")
        }
        (server, token, cut, other) = (s, t, c, o)
        _ = try await call("GET", cut + "/on")
        try await reset()
    }

    override func tearDown() async throws {
        XCUIApplication().terminate()
        guard !server.isEmpty else { return }
        _ = try await call("GET", cut + "/on")
        try await reset()
    }

    // MARK: Server and control

    @discardableResult
    func call(_ method: String, _ url: String, _ body: [String: Any]? = nil, token t: String? = nil) async throws -> (status: Int, json: [String: Any]) {
        var r = URLRequest(url: URL(string: url)!, timeoutInterval: 25)
        r.httpMethod = method
        if let t { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (d, a) = try await URLSession.shared.data(for: r)
        return ((a as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:])
    }

    func api(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> (status: Int, json: [String: Any]) {
        try await call(method, server + "/api/v2" + path, body, token: token)
    }

    func app(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> (status: Int, json: [String: Any]) {
        try await call(method, control + "/api/v2" + path, body, token: "t")
    }

    func profiles() async throws -> [[String: Any]] { try await api("GET", "/profiles").json["items"] as? [[String: Any]] ?? [] }

    /// Adult profile, no children, no decisions, kids area off
    func reset() async throws {
        guard try await api("GET", "/kids").json["enabled"] as? Bool == true else { return }
        let adult = try await profiles().first { $0["standard"] as? Bool == true }?["id"] as? String ?? ""
        _ = try await api("PATCH", "/me", ["profile_id": adult, "pin": pin])
        let u = try await api("POST", "/kids/unlock", ["pin": pin])
        XCTAssertEqual(u.status, 200, "unlock: \(u.json)")
        for id in try await titles() { _ = try await api("PUT", "/kids/releases/titles/\(id)", ["rule": NSNull()]) }
        for p in try await profiles() where p["child"] as? Bool == true { _ = try await api("DELETE", "/kids/profiles/\(p["id"]!)") }
        _ = try await api("PATCH", "/kids", ["enabled": false])
    }

    /// IDs up to an age rating, nil: all
    func titles(upTo fsk: Int? = nil) async throws -> [String] {
        let l = try await api("GET", "/titles?limit=50" + (fsk.map { "&fsk=\($0)" } ?? "")).json["items"] as? [[String: Any]] ?? []
        return l.compactMap { $0["id"] as? String }
    }

    /// Kids area with Mia, 6 years; `use`: this device changes into her profile
    func mia(use: Bool = true) async throws {
        let a = try await api("PATCH", "/kids", ["pin": pin])
        XCTAssertEqual(a.status, 200, "kids area on: \(a.json)")
        let p = try await api("POST", "/kids/profiles", ["name": "Mia", "age": 6])
        let id = try XCTUnwrap(p.json["id"] as? String, "child: \(p.json)")
        if use {
            let m = try await api("PATCH", "/me", ["profile_id": id])
            XCTAssertEqual(m.json["profile_id"] as? String, id)
        }
    }

    // MARK: App

    func start(token other: String? = nil) -> XCUIApplication {
        let a = XCUIApplication()
        a.launchArguments = ["-app.home", "library", "-server", server, "-server-token", other ?? token, "-setup-hints", "off", "-restore", "off",
                             "-profile-picker", "off", "-control-port", port, "-control-token", "t"]
        a.launch()
        pause(7)
        return a
    }

    func pause(_ s: Double) { Thread.sleep(forTimeInterval: s) }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    func picture(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    #if os(tvOS)
    func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.label))"
    }

    func press(_ b: XCUIRemote.Button) { XCUIRemote.shared.press(b); pause(0.7) }

    func go(_ app: XCUIApplication, _ id: String, _ b: XCUIRemote.Button = .down) {
        var way: [String] = []
        for _ in 0..<25 {
            let f = focus(app)
            if f == id { return }
            way.append(f)
            press(b)
        }
        picture(app, "lost-\(id)")
        XCTFail("no focus on \(id): \(way)")
    }
    #endif

    /// Opens what the child finds in place of the settings, up to the profile card
    func forParents(_ app: XCUIApplication) async throws {
        #if os(tvOS)
        for _ in 0..<5 { press(.up) }
        for _ in 0..<8 { press(.right) }
        picture(app, "settings-tab")
        XCTAssertFalse(element(app, "settings_open").exists, "no settings for the child")
        XCTAssertFalse(element(app, "settings_address").exists, "no addresses for the child")
        go(app, "settings_profile")
        press(.select)
        #else
        let r = try await self.app("POST", "/link", ["url": "cinevia://settings"])
        XCTAssertEqual(r.status, 200)
        pause(1.5)
        picture(app, "settings")
        XCTAssertTrue(element(app, "kids_parents").waitForExistence(timeout: 5), "only the way out for the parents")
        XCTAssertFalse(element(app, "app.age_rating").exists || element(app, "app.autoplay").exists, "no settings for the child")
        element(app, "kids_parents").tap()
        #endif
        XCTAssertTrue(element(app, "profile_picker").waitForExistence(timeout: 5))
    }

    // MARK: Tests

    func testStartWithoutServerStaysWithTheChild() async throws {
        try await mia()
        var app = start()
        app.terminate()
        _ = try await call("GET", cut + "/off")
        app = start()
        picture(app, "offline")
        try await forParents(app)
        XCTAssertTrue(element(app, "profile_offline").waitForExistence(timeout: 5), "says why nobody can be chosen")
        picture(app, "offline-parents")
        // Back again, without a restart: the profiles appear, leaving takes the PIN
        _ = try await call("GET", cut + "/on")
        let adult = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'profile:'")).firstMatch
        XCTAssertTrue(adult.waitForExistence(timeout: 45), "profiles after the return")
        picture(app, "back")
        let s = try await self.app("GET", "/profile")
        XCTAssertEqual(s.json["snapshot"] as? String, "present", "\(s.json)")
        let me = try await api("GET", "/me")
        XCTAssertEqual(me.json["profile_id"] as? String, s.json["active"] as? String)
    }

    /// The parents removed the device on the server: it can be paired again, there is no dead end
    func testRemovedDeviceCanPairAgain() async throws {
        try await mia()
        var app = start()
        app.terminate()
        app = start(token: "mh1_removed")
        pause(3)
        let link = try await self.app("POST", "/link", ["url": "cinevia://server"])
        XCTAssertEqual(link.status, 200)
        XCTAssertTrue(element(app, "server_address").waitForExistence(timeout: 10), "server page is open again")
        XCTAssertFalse(element(app, "child_server").exists)
        picture(app, "removed")
    }

    func testNoWayToAnotherServer() async throws {
        try await mia()
        let app = start()
        XCTAssertFalse(element(app, "bar:server").exists, "no server in the sidebar")
        let link = try await self.app("POST", "/link", ["url": "cinevia://server"])
        XCTAssertEqual(link.status, 200)
        pause(1.5)
        picture(app, "server-link")
        XCTAssertFalse(element(app, "server_address").exists, "no field for an address")
        XCTAssertTrue(element(app, "child_server").exists)
        let direct = try await self.app("POST", "/server", ["address": other])
        XCTAssertEqual(direct.status, 403, "\(direct.json)")
        let l = try await self.app("GET", "/server").json["servers"] as? [[String: Any]] ?? []
        XCTAssertEqual(l.first { $0["connected"] as? Bool == true }?["address"] as? String, server, "\(l)")
        // An invitation does not even ask (key and code are made up)
        let k = String(repeating: "A", count: 43) + "%3D"
        let i = try await self.app("POST", "/link", ["url": "cinevia://connect#v=1&a=192.0.2.1:1&k=\(k)&i=inv-1&s=\(k.dropLast(3))"])
        XCTAssertEqual(i.status, 200, "\(i.json)")
        pause(1)
        picture(app, "invitation")
        for id in ["invitation_here", "invitation_cancel"] { XCTAssertFalse(element(app, id).exists, id) }
        // The same server again is allowed: it may have a new address
        let same = try await self.app("POST", "/server", ["address": server])
        XCTAssertEqual(same.status, 200, "\(same.json)")
    }

    func testReleasedTitlePlays() async throws {
        let rated = try await titles(upTo: 18), low = try await titles(upTo: 6)
        let above = try XCTUnwrap(rated.first { !low.contains($0) }, "\(rated)")
        let unrated = try await titles().filter { !rated.contains($0) }
        try await mia(use: false)
        for id in [above, unrated[0]] {
            let r = try await api("PUT", "/kids/releases/titles/\(id)", ["rule": "released"])
            XCTAssertEqual(r.status, 200, "\(r.json)")
        }
        let child = try await profiles().first { $0["child"] as? Bool == true }?["id"] as? String ?? ""
        _ = try await api("PATCH", "/me", ["profile_id": child])
        let app = start()
        for id in [above, unrated[0]] {
            let r = try await self.app("POST", "/link", ["url": "cinevia://play/\(id)"])
            XCTAssertEqual(r.status, 200, "\(id): \(r.json)")
            pause(3)
            picture(app, "plays-\(id)")
            let s = try await self.app("GET", "/state")
            XCTAssertGreaterThan(s.json["position"] as? Double ?? 0, 0, "\(id): \(s.json)")
        }
        let no = try await self.app("POST", "/link", ["url": "cinevia://play/\(unrated[1])"])
        XCTAssertNotEqual(no.status, 200, "without a decision it stays locked")
    }

    #if os(tvOS)
    func testUnratedListKeepsTheButton() async throws {
        try await mia(use: false)
        let before = try await api("GET", "/kids/unrated").json["items"] as? [[String: Any]] ?? []
        XCTAssertGreaterThanOrEqual(before.count, 3, "titles without a rating")
        _ = try await api("DELETE", "/kids/unlock")
        let app = start()
        for _ in 0..<5 { press(.up) }
        for _ in 0..<8 { press(.right) }
        go(app, "settings_open")
        press(.select)
        go(app, "kids_open")
        press(.select)
        go(app, "kids_pin")
        press(.select)
        app.typeText(pin)
        press(.menu)
        go(app, "kids_pin_ok")
        press(.select)
        pause(1.5)
        go(app, "kids_unrated")
        press(.select)
        pause(1.5)
        for _ in 0..<3 where !focus(app).hasPrefix("kids_hide:") { press(.right) }
        let first = focus(app)
        XCTAssertTrue(first.hasPrefix("kids_hide:"), first)
        press(.select)
        pause(1.5)
        let second = focus(app)
        picture(app, "after-hide")
        XCTAssertTrue(second.hasPrefix("kids_hide:") && second != first, "\(first) -> \(second)")
        press(.select)
        pause(1.5)
        XCTAssertTrue(focus(app).hasPrefix("kids_hide:"), focus(app))
        let left = try await api("GET", "/kids/unrated").json["items"] as? [[String: Any]] ?? []
        XCTAssertEqual(left.count, before.count - 2, "two hidden, none released by accident")
    }

    func testPairingCodeCanBeCancelled() async throws {
        let app = start()
        for way in [XCUIRemote.Button.select, .menu] {
            let before = focus(app)
            let r = try await call("POST", control + "/api/v2/pairing?scope=remote",
                                   ["device_name": "Test phone", "device_kind": "phone", "platform": "ios"])
            XCTAssertEqual(r.status, 201, "\(r.json)")
            XCTAssertTrue(element(app, "pairing_cancel").waitForExistence(timeout: 5))
            pause(1)
            picture(app, "pairing")
            XCTAssertEqual(focus(app), "pairing_cancel")
            press(way)
            XCTAssertTrue(element(app, "pairing_cancel").waitForNonExistence(timeout: 5), "cancelled")
            press(.down)
            XCTAssertFalse(focus(app).isEmpty, "the remote works again, before: \(before)")
        }
    }
    #endif
}
#endif

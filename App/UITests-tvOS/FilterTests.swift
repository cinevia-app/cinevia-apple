import XCTest

/// Filter bar, metadata and age rating with the Siri Remote against the demo server (scripts/demo-server.sh):
///
///     scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_DEMO=http://127.0.0.1:8799 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/FilterTests
@MainActor
final class FilterTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func start(_ extra: [String] = [], startPage: String = "library") throws -> XCUIApplication {
        guard let demo = env["CINEVIA_DEMO"] else { throw XCTSkip("CINEVIA_DEMO missing (demo server)") }
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", startPage, "-server", demo, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-setup-hints", "off"] + extra
        app.launch()
        return app
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func focus(_ app: XCUIApplication) -> String {
        let e = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        guard e.exists else { return "" }
        if !e.identifier.isEmpty { return e.identifier }
        let own = e.descendants(matching: .any).matching(NSPredicate(format: "identifier != ''")).firstMatch
        return own.exists ? own.identifier : "(\(e.elementType.rawValue) \(e.label))"
    }

    /// Identifiers of the tiles that appear while moving down through the grid (it creates them only while scrolling)
    func ids(_ app: XCUIApplication, steps: Int = 8) -> Set<String> {
        var s = Set<String>()
        let p = NSPredicate(format: "identifier BEGINSWITH 'title:' OR identifier BEGINSWITH 'series:' OR identifier BEGINSWITH 'continue_watching:'")
        for _ in 0..<steps {
            for e in app.descendants(matching: .any).matching(p).allElementsBoundByIndex { s.insert(e.identifier) }
            pressButton(app, .down)
        }
        for e in app.descendants(matching: .any).matching(p).allElementsBoundByIndex { s.insert(e.identifier) }
        return s
    }

    @discardableResult
    func pressButton(_ app: XCUIApplication, _ key: XCUIRemote.Button, _ n: Int = 1) -> String {
        for _ in 0..<n {
            remote.press(key)
            Thread.sleep(forTimeInterval: 0.6)
        }
        let f = focus(app)
        print("FOCUS after \(key.rawValue): \(f)")
        return f
    }

    /// From the first tile up into the filter bar, right to Krimi, OK: only crime titles; down into the grid.
    func testFilterBarWithRemote() throws {
        let app = try start()
        // Library loaded; the header with search and filter bar may be scrolled out of view (start focus in the grid)
        XCTAssertTrue(element(app, "title:tit-2001").waitForExistence(timeout: 30) || element(app, "genre:all").exists, "Library")
        Thread.sleep(forTimeInterval: 2)
        var f = focus(app)
        print("FOCUS start: \(f)")
        // Engine 51: sorting is in the header above, the bar starts with the server picker
        let bar = { (k: String) in k.hasPrefix("genre:") || k == "server_choice_open" || k == "years" }
        for _ in 0..<8 where !bar(f) { f = pressButton(app, .up) }
        XCTAssertTrue(bar(f), "up into the filter bar: \(f)")
        for _ in 0..<16 where f != "genre:crime" {
            let before = f
            f = pressButton(app, .right)
            if f == before { break }
        }
        XCTAssertEqual(f, "genre:crime", "right to Krimi")
        XCTAssertEqual(pressButton(app, .select), "genre:crime", "Focus stays on the chosen genre")
        XCTAssertTrue(element(app, "title:tit-2005").waitForExistence(timeout: 10), "Crime: Faehre")
        XCTAssertFalse(element(app, "title:tit-2001").exists, "Crime: no Uhrmacherin")
        let down = pressButton(app, .down)
        XCTAssertTrue(down.hasPrefix("title:") || down.hasPrefix("series:"), "down into the filtered grid: \(down)")
        // back into the bar and clear the filter (second OK on the same genre)
        var g = pressButton(app, .up)
        for _ in 0..<16 where g != "genre:crime" {
            let before = g
            g = pressButton(app, g.hasPrefix("genre:") || g == "server_choice_open" || g == "years" ? .right : .up)
            if g == before { break }
        }
        pressButton(app, .select)
        XCTAssertTrue(element(app, "title:tit-2001").waitForExistence(timeout: 10), "Filter cleared")
        // "Sonstiges" at the far right: OK expands the single genres (does not filter), the focus stays
        var h = focus(app)
        for _ in 0..<20 where h != "genre:other" {
            let before = h
            h = pressButton(app, .right)
            if h == before { break }
        }
        XCTAssertEqual(h, "genre:other", "Sonstiges at the end of the bar")
        XCTAssertFalse(element(app, "genre:Q5398426").exists, "collapsed: no single genre")
        XCTAssertEqual(pressButton(app, .select), "genre:other", "Focus stays on Sonstiges")
        XCTAssertTrue(element(app, "genre:Q5398426").waitForExistence(timeout: 5), "expanded: TV series")
        XCTAssertTrue(element(app, "title:tit-2001").exists, "Expanding does not filter")
        XCTAssertEqual(pressButton(app, .right), "genre:Q5398426", "the single genre to the right")
    }

    /// Finding 17: the buttons of the header and filter bar were white pills without text on the Apple TV screenshot.
    /// Checks per button (server picker, sorting, years, all genres, Familie, Krimi with focus) in the system's image
    /// and in the app's own screenshot (`GET /api/v2/screenshot`, the path from finding 17): enough pixels differ
    /// clearly from the background (text), dark background without focus, light background with focus (`BarButtonStyle`).
    func testBarWithReadableText() async throws {
        let port = 47882, token = "bar"
        let app = try start(["-control-port", String(port), "-control-token", token])
        XCTAssertTrue(element(app, "genre:crime").waitForExistence(timeout: 30), "Filter bar")
        try await Task.sleep(for: .seconds(2))
        var f = focus(app)
        // Engine 51: sorting is in the header above, the bar starts with the server picker
        let bar = { (k: String) in k.hasPrefix("genre:") || k == "server_choice_open" || k == "years" }
        for _ in 0..<8 where !bar(f) { f = pressButton(app, .up) }
        for _ in 0..<16 where f != "genre:crime" {
            let before = f
            f = pressButton(app, .right)
            if f == before { break }
        }
        XCTAssertEqual(f, "genre:crime", "Focus on Krimi")
        try await Task.sleep(for: .seconds(1))
        let system = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "bar-system"
        attachment.lifetime = .keepAlways
        add(attachment)
        let own = try await Self.screenCapture(port: port, token: token)
        let a2 = XCTAttachment(image: UIImage(cgImage: own))
        a2.name = "bar-app"
        a2.lifetime = .keepAlways
        add(a2)
        let points = app.frame.size
        for id in ["server_choice_open", "sort", "years", "genre:all", "genre:family", "genre:crime"] {
            let e = element(app, id)
            guard e.exists else {
                XCTAssertEqual(id, "server_choice_open", "\(id) missing")
                continue
            }
            let hasFocus = id == "genre:crime"
            for (source, image) in [("System", system), ("App", own)] {
                let m = Self.measure(image, rect: e.frame, points: points)
                print("BAR \(source) \(id): background \(m.reason), text \(m.typeface) of \(m.pixel)")
                XCTAssertGreaterThan(m.pixel, 200, "\(source) \(id): rectangle \(e.frame)")
                XCTAssertGreaterThan(Double(m.typeface) / Double(max(1, m.pixel)), 0.015, "\(source) \(id): text visible")
                if hasFocus {
                    XCTAssertGreaterThan(m.reason, 0.8, "\(source) \(id): light background with focus")
                } else {
                    XCTAssertLessThan(m.reason, 0.6, "\(source) \(id): dark background without focus")
                }
            }
        }
    }

    /// The app's own screenshot via the control API (points, PNG)
    static func screenCapture(port: Int, token: String) async throws -> CGImage {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2/screenshot")!)
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: r)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap(UIImage(data: data)?.cgImage, "PNG of the app")
    }

    /// Brightness in the rectangle (points, converted to the image): `reason` = median (0...1), `typeface` = pixels that
    /// differ from it by at least 0.35. A margin of 18 % per side is left out (rounding, shadow, neighbors).
    static func measure(_ image: CGImage, rect: CGRect, points: CGSize) -> (reason: Double, typeface: Int, pixel: Int) {
        let sx = CGFloat(image.width) / max(1, points.width), sy = CGFloat(image.height) / max(1, points.height)
        let r = rect.insetBy(dx: rect.width * 0.18, dy: rect.height * 0.18)
        let px = CGRect(x: r.minX * sx, y: r.minY * sy, width: r.width * sx, height: r.height * sy).integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard px.width > 0, px.height > 0, let part = image.cropping(to: px) else { return (0, 0, 0) }
        let w = part.width, h = part.height
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &raw, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return (0, 0, 0) }
        ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        var bright = [Double]()
        bright.reserveCapacity(w * h)
        for i in stride(from: 0, to: raw.count, by: 4) {
            bright.append((0.2126 * Double(raw[i]) + 0.7152 * Double(raw[i + 1]) + 0.0722 * Double(raw[i + 2])) / 255)
        }
        let reason = bright.sorted()[bright.count / 2]
        return (reason, bright.filter { abs($0 - reason) >= 0.35 }.count, bright.count)
    }

    /// Continue Watching: Nordlicht (FSK 12) top left; OK shows the detail page with metadata. Own initial state:
    /// Nordlicht last watched (earlier tests in the run play tit-2001, which would otherwise be first).
    func testDetailPageWithMetadata() throws {
        if let demo = env["CINEVIA_DEMO"] {
            ServerData.demoLastWatched(demo, token: env["CINEVIA_DEMO_TOKEN"] ?? "demo", title: "tit-2002", position: 2310)
        }
        let app = try start(startPage: "start")
        let first = element(app, "continue-watching:tit-2002")
        XCTAssertTrue(first.waitForExistence(timeout: 30), "Continue Watching with Nordlicht")
        Thread.sleep(forTimeInterval: 2)
        var f = focus(app)
        // Start page: focus on Play in the header, Continue Watching below
        for _ in 0..<6 where f != "continue-watching:tit-2002" { f = pressButton(app, f.hasPrefix("continue_watching:") ? .left : .down) }
        XCTAssertEqual(f, "continue-watching:tit-2002")
        pressButton(app, .select)
        XCTAssertTrue(element(app, "meta:fsk").waitForExistence(timeout: 15), "FSK badge")
        for id in ["meta:header", "meta:original_title", "meta:director", "meta:cast", "meta:content"] {
            XCTAssertTrue(element(app, id).exists, "\(id)")
        }
        let d = focus(app)
        XCTAssertTrue(d.hasPrefix("continue:") || d.hasPrefix("play:"), "Focus on Resume/Play despite the header: \(d)")
    }

    /// Up to FSK 12: 16, 18 and the title without FSK are missing, also in Continue Watching (Halbmond-7, FSK 16).
    func testAgeRating() throws {
        let app = try start(["-app.age-rating", "12", "-age-rating-pin", "4711"], startPage: "start")
        XCTAssertTrue(element(app, "continue-watching:tit-2002").waitForExistence(timeout: 30), "Continue Watching with Nordlicht (FSK 12)")
        Thread.sleep(forTimeInterval: 2)
        let watched = ids(app)
        print("AGERATING seen: \(watched.sorted())")
        XCTAssertTrue(watched.contains("title:tit-2002"), "FSK 12 in the grid")
        for id in ["title:tit-2004", "title:tit-2005", "title:tit-2009", "continue-watching:tit-2004"] {
            XCTAssertFalse(watched.contains(id), "\(id) hidden")
        }
    }
}

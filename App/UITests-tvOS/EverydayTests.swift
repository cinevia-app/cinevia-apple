import XCTest

/// Languages per series and "Watched" by hand, against a real server with a series of three episodes and two movies; every
/// file with German and English audio and subtitles, longer than two minutes.
///
///     TEST_RUNNER_CINEVIA_SERVER=http://… TEST_RUNNER_CINEVIA_TOKEN=… xcodebuild test … -only-testing:Cinevia-tvOS-UITests/EverydayTests
@MainActor
final class EverydayTests: XCTestCase {
    var remote: XCUIRemote { XCUIRemote.shared }
    var env: [String: String] { ProcessInfo.processInfo.environment }
    let port = 47905

    override func setUp() async throws { continueAfterFailure = false }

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

    func press(_ b: XCUIRemote.Button) { remote.press(b); Thread.sleep(forTimeInterval: 0.7) }

    func go(_ app: XCUIApplication, _ id: String, _ b: XCUIRemote.Button = .down, tries: Int = 15) {
        var way: [String] = []
        for _ in 0..<tries {
            let f = focus(app)
            if f == id { return }
            way.append(f)
            press(b)
        }
        picture("lost-\(id)")
        XCTFail("no focus on \(id): \(way)")
    }

    func picture(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    func request(_ base: String, _ token: String, _ path: String, _ body: [String: Any]? = nil, method: String? = nil) throws -> (Int, [String: Any]) {
        var r = URLRequest(url: URL(string: base + "/api/v2/" + path)!, timeoutInterval: 60)
        r.httpMethod = method ?? (body == nil ? "GET" : "POST")
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        var result = (0, [String: Any]())
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { d, a, _ in
            let o = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            result = ((a as? HTTPURLResponse)?.statusCode ?? 0, o)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 65)
        return result
    }

    @discardableResult
    func app(_ path: String, _ body: [String: Any]? = nil) throws -> [String: Any] {
        let a = try request("http://127.0.0.1:\(port)", "t", path, body)
        XCTAssertTrue((200..<300).contains(a.0), "\(path) \(body ?? [:]): \(a)")
        return a.1
    }

    func server(_ path: String, _ method: String = "GET") throws -> (Int, [String: Any]) {
        try request(env["CINEVIA_SERVER"]!, env["CINEVIA_TOKEN"]!, path, method: method)
    }

    /// Selected languages, "" = none
    func languages() throws -> (audio: String, subtitle: String) {
        Thread.sleep(forTimeInterval: 1.5)
        let tracks = try XCTUnwrap(app("tracks")["tracks"] as? [[String: Any]])
        func selected(_ kind: String) -> String {
            tracks.first { $0["kind"] as? String == kind && $0["selected"] as? Bool == true }?["language"] as? String ?? ""
        }
        return (selected("audio"), selected("subtitle"))
    }

    /// Episodes in order, movies
    func titles() throws -> (episodes: [String], movies: [String]) {
        let items = try XCTUnwrap(server("titles?limit=50").1["items"] as? [[String: Any]])
        let episodes = items.filter { $0["series"] is [String: Any] }
            .sorted { (($0["series"] as? [String: Any])?["episode"] as? Int ?? 0) < (($1["series"] as? [String: Any])?["episode"] as? Int ?? 0) }
        let movies = items.filter { !($0["series"] is [String: Any]) }
        return (episodes.compactMap { $0["id"] as? String }, movies.compactMap { $0["id"] as? String })
    }

    func start() throws -> XCUIApplication {
        guard let s = env["CINEVIA_SERVER"], let t = env["CINEVIA_TOKEN"] else { throw XCTSkip("CINEVIA_SERVER, CINEVIA_TOKEN missing") }
        let a = XCUIApplication()
        a.launchArguments = ["-server", s, "-server-token", t, "-setup-hints", "off", "-restore", "off",
                             "-control-port", String(port), "-control-token", "t",
                             // Without a setting the audio follows the system language
                             "-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        a.launch()
        Thread.sleep(forTimeInterval: 8)
        // "Continue Watching" is on the first tab
        for _ in 0..<3 { press(.up) }
        for _ in 0..<6 { press(.left) }
        press(.down)
        return a
    }

    func testLanguagesStayWithTheSeries() throws {
        let a = try start()
        let t = try titles()
        XCTAssertEqual(t.episodes.count, 3)
        try app("playback", ["title_id": t.episodes[0]])
        let usual = try languages()
        print("USUAL \(usual)")
        XCTAssertNotEqual(usual.audio, "eng", "the choice must differ from the settings")
        try app("audio-track", ["language": "eng"])
        try app("subtitles", ["language": "ger"])
        try app("playback", ["title_id": t.episodes[1]])
        var now = try languages()
        XCTAssertEqual(now.audio, "eng", "next episode: chosen audio")
        XCTAssertEqual(now.subtitle, "ger", "next episode: chosen subtitles")
        try app("playback", ["title_id": t.movies[0]])
        now = try languages()
        XCTAssertEqual(now.audio, usual.audio, "a movie keeps the settings")
        XCTAssertEqual(now.subtitle, usual.subtitle)

        // It also survives a restart; back to the usual languages ends the exception
        a.terminate()
        _ = try start()
        try app("playback", ["title_id": t.episodes[2]])
        now = try languages()
        XCTAssertEqual(now.audio, "eng", "after a restart")
        try app("audio-track", ["language": usual.audio])
        try app("subtitles", ["off": true])
        try app("playback", ["title_id": t.episodes[0]])
        now = try languages()
        XCTAssertEqual(now.audio, usual.audio)
        XCTAssertEqual(now.subtitle, "")
    }

    func testWatchedByHand() throws {
        var a = try start()
        let t = try titles()
        for id in t.episodes + t.movies { _ = try server("progress/\(id)", "DELETE") }
        // A started movie and a started episode
        for id in [t.movies[0], t.episodes[0]] {
            try app("playback", ["title_id": id, "position": 60])
            Thread.sleep(forTimeInterval: 9)
            try app("commands", ["command": "stop"])
            Thread.sleep(forTimeInterval: 3)
        }
        XCTAssertEqual(try server("progress/\(t.movies[0])").0, 200)

        // Title page of the episode: More -> watched
        try app("link", ["url": "cinevia://title/\(t.episodes[0])"])
        Thread.sleep(forTimeInterval: 3)
        picture("1-title")
        go(a, "more", .right)
        press(.select)
        Thread.sleep(forTimeInterval: 1)
        picture("2-menu")
        XCTAssertTrue(element(a, "mark_watched").exists)
        press(.select)
        Thread.sleep(forTimeInterval: 2)
        picture("3-watched")
        XCTAssertEqual(try server("progress/\(t.episodes[0])").1["watched"] as? Bool, true)

        // Start page: the series goes on with episode 2; long press removes it, then the movie
        a.terminate()
        a = try start()
        picture("3b-start")
        XCTAssertTrue(element(a, "continue_watching:\(t.episodes[1])").waitForExistence(timeout: 10), "episode 2 is next")
        go(a, "continue_watching:\(t.episodes[1])")
        remote.press(.select, forDuration: 1.5)
        Thread.sleep(forTimeInterval: 1.5)
        picture("4-card-menu")
        XCTAssertTrue(element(a, "continue_watching_remove").exists)
        press(.down)
        press(.select)
        XCTAssertTrue(element(a, "continue_watching:\(t.episodes[1])").waitForNonExistence(timeout: 6), "series removed")
        XCTAssertEqual(try server("progress/\(t.episodes[0])").1["watched"] as? Bool, true, "the watched episode stays")
        go(a, "continue_watching:\(t.movies[0])")
        remote.press(.select, forDuration: 1.5)
        Thread.sleep(forTimeInterval: 1.5)
        press(.down)
        press(.select)
        XCTAssertTrue(element(a, "continue_watching:\(t.movies[0])").waitForNonExistence(timeout: 6), "movie removed")
        XCTAssertEqual(try server("progress/\(t.movies[0])").0, 404)
        Thread.sleep(forTimeInterval: 1)
        picture("5-start-after")

        // The series stays away after a restart and comes back as soon as somebody goes on watching
        a.terminate()
        a = try start()
        XCTAssertFalse(element(a, "continue_watching:\(t.episodes[1])").exists, "still hidden")
        try app("playback", ["title_id": t.episodes[1], "position": 60])
        Thread.sleep(forTimeInterval: 9)
        try app("commands", ["command": "stop"])
        Thread.sleep(forTimeInterval: 3)
        a.terminate()
        a = try start()
        XCTAssertTrue(element(a, "continue_watching:\(t.episodes[1])").waitForExistence(timeout: 10), "back again")

        // Series page: long press on an episode never played
        let series = try XCTUnwrap(XCTUnwrap((server("titles/\(t.episodes[2])").1["identity"] as? [String: Any])?["series"] as? [String: Any])["id"] as? String)
        try app("link", ["url": "cinevia://series/\(series)"])
        Thread.sleep(forTimeInterval: 3)
        go(a, "episode:\(t.episodes[2])")
        remote.press(.select, forDuration: 1.5)
        Thread.sleep(forTimeInterval: 1.5)
        picture("6-episode-menu")
        press(.select)
        Thread.sleep(forTimeInterval: 2)
        picture("7-series")
        XCTAssertEqual(try server("progress/\(t.episodes[2])").1["watched"] as? Bool, true, "episode by long press")

        // Unwatched on the title page
        try app("link", ["url": "cinevia://title/\(t.episodes[0])"])
        Thread.sleep(forTimeInterval: 3)
        go(a, "more", .right)
        press(.select)
        XCTAssertTrue(element(a, "mark_unwatched").waitForExistence(timeout: 3))
        press(.select)
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(try server("progress/\(t.episodes[0])").0, 404)
    }
}

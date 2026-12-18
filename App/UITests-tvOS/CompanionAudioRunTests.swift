import XCTest

/// Companion audio (task Engine 54): the app reports DTS as restricted, takes the offer's companion audio track (audio
/// from an audio file, video from the version) and writes the audio path and audio/video offset into the measurement
/// run. Against the companion audio mock in front of the demo server (the demo server does not support companion audio yet):
///
///     scripts/demo-server.sh --background
///     scripts/companion-audio-mock.py &
///     TEST_RUNNER_CINEVIA_COMPANION_AUDIO=http://127.0.0.1:8790 xcodebuild test -project Cinevia.xcodeproj -scheme Cinevia-tvOS \
///       -destination 'platform=tvOS Simulator,name=…' -only-testing:Cinevia-tvOS-UITests/CompanionAudioRunTests
@MainActor
final class CompanionAudioRunTests: XCTestCase {
    var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    /// Mock control (mode, counters)
    func mock(_ base: String, _ path: String, body: [String: Any]? = nil) throws -> [String: Any] {
        var r = URLRequest(url: try XCTUnwrap(URL(string: base + path)))
        if let body {
            r.httpMethod = "POST"
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var last = "-"
        for attempt in 1...3 {
            var result: Data?
            var status = 0
            let done = expectation(description: "\(path) \(attempt)")
            URLSession.shared.dataTask(with: r) { d, a, f in
                result = d
                status = (a as? HTTPURLResponse)?.statusCode ?? 0
                if let f { last = "\(f)" }
                done.fulfill()
            }.resume()
            wait(for: [done], timeout: 10)
            if status == 200, let d = result, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return o }
            last = "HTTP \(status) \(String(decoding: result ?? Data(), as: UTF8.self).prefix(200)) \(last)"
            Thread.sleep(forTimeInterval: 1)
        }
        XCTFail("Mock \(path): \(last)")
        return [:]
    }

    func start(_ base: String, _ further: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-server", base, "-server-token", env["CINEVIA_DEMO_TOKEN"] ?? "demo", "-metrics",
                               "-diag.play", "tit-2001", "-diag.log", "1", "-diag.awake", "0",
                               "-app.hls_disc_image", "NO"] + further
        app.launch()
        return app
    }

    /// Playback over: the metrics panel is gone (the start screen is already beneath the player)
    func waitForEnd(_ app: XCUIApplication, _ deadline: TimeInterval) {
        let method = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element(app, "playback_metrics"))
        XCTAssertEqual(XCTWaiter().wait(for: [method], timeout: deadline), .completed, "Playback ends after the duration")
    }

    func lastRun(since: Date) throws -> (URL, [String: Any]) {
        var found: URL?
        for _ in 0..<120 where found == nil {
            found = Self.diagnosticsFolder(since: since)
            if found == nil { Thread.sleep(forTimeInterval: 0.5) }
        }
        let folder = try XCTUnwrap(found, "finished last-run.json in the app container")
        let z = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("last-run.json"))) as? [String: Any])
        print("LAST-RUN \(z)")
        return (folder, z)
    }

    /// Like `DiagnosticsRunTests` (diagnostics folder): among the siblings of its own container, the one with the newest finished
    /// `last-run.json`
    static func diagnosticsFolder(since: Date) -> URL? {
        let fm = FileManager.default
        let own = URL(fileURLWithPath: NSHomeDirectory())
        let all = (try? fm.contentsOfDirectory(at: own.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        var best: (URL, Date)?
        for c in all {
            for part in ["Documents/Diagnostics", "Library/Caches/Diagnostics"] {
                let o = c.appendingPathComponent(part)
                let d = o.appendingPathComponent("last-run.json")
                guard let a = try? fm.attributesOfItem(atPath: d.path), let m = a[.modificationDate] as? Date, m >= since,
                      let z = try? JSONSerialization.jsonObject(with: Data(contentsOf: d)) as? [String: Any],
                      z["result"] as? String != "running" else { continue }
                if best == nil || m > best!.1 { best = (o, m) }
            }
        }
        return best?.0
    }

    /// Companion audio selected and played, `audio_limited` reported, offset within target after start and scrubbing
    func testCompanionAudioInMeasurementRun() throws {
        guard let base = env["CINEVIA_COMPANION_AUDIO"] else { throw XCTSkip("CINEVIA_COMPANION_AUDIO missing (companion audio mock)") }
        _ = try mock(base, "/mock/mode", body: ["mode": "on"])
        _ = try mock(base, "/mock/reset", body: [:])
        let beginning = Date()
        let app = start(base, ["-diag.duration", "9", "-diag.step", "3", "-diag.seek", "1"])
        XCTAssertTrue(element(app, "playback_metrics").waitForExistence(timeout: 40), "Playback starts without input")
        waitForEnd(app, 90)
        let (folder, z) = try lastRun(since: beginning)
        XCTAssertEqual(z["audio_path"] as? String, "companion_audio_own", "Audio path")
        XCTAssertEqual(z["result"] as? String, "ok", "Error: \(z["error"] ?? "-")")
        let offset = try XCTUnwrap(z["offset"] as? [[String: Any]], "Offset per event")
        let events = offset.compactMap { $0["event"] as? String }
        XCTAssertTrue(events.contains("start") && events.contains("seek"), "\(events)")
        for v in offset {
            XCTAssertEqual(v["method"] as? String, "companion_audio_versus_original", "\(v)")
            XCTAssertEqual(v["in_target"] as? Bool, true, "\(v)")
            XCTAssertLessThanOrEqual(abs(v["offset_ms"] as? Double ?? 99), 20, "\(v)")
        }
        // Log: audio path and offset events, negotiation names the companion audio
        let name = try XCTUnwrap(z["protocol"] as? String)
        let lines = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8).split(separator: "\n")
            .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let kinds = Set(lines.compactMap { $0["event"] as? String })
        for e in ["audio_path", "offset", "seek"] { XCTAssertTrue(kinds.contains(e), "Event \(e)") }
        XCTAssertTrue((z["negotiate"] as? String ?? "").contains("companion audio ger dat-companion-audio#20001"), "\(z["negotiate"] ?? "-")")
        // The app reports DTS as restricted and has read the audio file
        let snapshot = try mock(base, "/mock/status")
        XCTAssertGreaterThanOrEqual(snapshot["with_restriction"] as? Int ?? 0, 1)
        XCTAssertEqual(snapshot["restriction"] as? [String], ["dts", "dtshd"])
        XCTAssertGreaterThanOrEqual(snapshot["stream_requests"] as? Int ?? 0, 1)
    }

    /// Audio file unreadable: playback continues with the original track, the notice is visible at the top, the
    /// measurement run names the error
    func testAudioFileUnreachableVisible() throws {
        guard let base = env["CINEVIA_COMPANION_AUDIO"] else { throw XCTSkip("CINEVIA_COMPANION_AUDIO missing (companion audio mock)") }
        _ = try mock(base, "/mock/mode", body: ["mode": "broken"])
        defer { _ = try? mock(base, "/mock/mode", body: ["mode": "on"]) }
        let beginning = Date()
        let app = start(base, ["-diag.duration", "8"])
        XCTAssertTrue(element(app, "audio_limited").waitForExistence(timeout: 40), "Notice over the picture")
        waitForEnd(app, 90)
        let (_, z) = try lastRun(since: beginning)
        XCTAssertEqual(z["audio_path"] as? String, "same_file", "Original track plays")
        let failure = (z["error"] as? [String]) ?? []
        XCTAssertTrue(failure.contains { $0.hasPrefix("Companion audio: Audio file unavailable") }, "\(failure)")
        XCTAssertGreaterThanOrEqual(z["seconds"] as? Int ?? 0, 3, "Playback ran")
    }
}

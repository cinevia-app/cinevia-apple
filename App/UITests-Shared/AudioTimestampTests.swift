import XCTest

/// Audio with rounded timestamps (task Engine 9, item 0: clicks in all movies on the Apple TV). TestData/
/// audio_rounded.mkv (scripts/test-files.sh 4d): DTS 5.1 and AAC in Matroska, timestamps rounded to 1 ms. The app plays
/// 8 s per track; via the control API (diagnose) every packet must join the previous one: many retimed, no real
/// discontinuities, no underruns, never flushed automatically. The test cannot listen; that is run AG on the device.
/// macOS: the app sandbox cannot read the path (as in docs/spike-8-dts.md), skipped there.
@MainActor
final class AudioTimestampTests: XCTestCase {
    let port = 47_905

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func readInto(_ path: String, method: String = "GET", body: [String: Any]? = nil) throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 10)
        r.httpMethod = method
        r.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var data: Data?
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: r) { d, _, _ in data = d; done.fulfill() }.resume()
        wait(for: [done], timeout: 15)
        return try XCTUnwrap(data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }, path)
    }

    func testRoundedTimestampsAreContiguous() throws {
        #if os(macOS)
        throw XCTSkip("Mac app sandbox cannot read TestData/")
        #else
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let medium = root.appendingPathComponent("TestData/audio_rounded.mkv")
        guard FileManager.default.fileExists(atPath: medium.path) else { throw XCTSkip("TestData/audio_rounded.mkv missing (scripts/test-files.sh)") }
        let app = XCUIApplication()
        app.launchArguments = ["-open", medium.path, "-control-port", String(port), "-control-token", "t",
                               "-setup-hints", "off"]
        app.launch()
        #if os(tvOS)
        // A film starts without the control bar there
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 1.1)
            if (try? readInto("/state")["status"] as? String) == "playing" { break }
        }
        #else
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "play_pause").firstMatch.waitForExistence(timeout: 30), "Playback")
        #endif
        // Tracks: first the selected one (DTS, ger), then AAC
        let tracks = (try readInto("/tracks")["tracks"] as? [[String: Any]] ?? []).filter { $0["kind"] as? String == "audio" }
        XCTAssertEqual(tracks.count, 2, "two audio tracks")
        for track in tracks {
            let number = try XCTUnwrap(track["number"] as? Int)
            _ = try readInto("/audio-track", method: "POST", body: ["track": number])
            Thread.sleep(forTimeInterval: 8)
            let d = try readInto("/diagnostics")
            let fromPoint = try XCTUnwrap(d["audioBuffer"] as? [String: Any], "audioBuffer")
            let retimed = fromPoint["retimed"] as? Int ?? 0, jumps = fromPoint["discontinuities"] as? Int ?? -1
            let underrunCount = fromPoint["underruns"] as? Int ?? -1, flushed = fromPoint["autoFlushes"] as? Int ?? -1
            print("AUDIOTIME track \(number) \(track["codec"] ?? "?"): \(d["audioFormat"] ?? "?"), retimed \(retimed), discontinuities \(jumps), "
                  + "underruns \(underrunCount), flushed \(flushed), clock \(d["time"] ?? "?")")
            XCTAssertGreaterThan(retimed, 100, "Track \(number): timestamps retimed")
            XCTAssertEqual(jumps, 0, "Track \(number): no real discontinuities")
            XCTAssertEqual(underrunCount, 0, "Track \(number): no underruns")
            XCTAssertEqual(flushed, 0, "Track \(number): never flushed automatically")
        }
        #endif
    }
}

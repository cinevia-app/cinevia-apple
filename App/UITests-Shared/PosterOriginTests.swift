import XCTest

/// Posters with origin and image credit (task Engine 39, server session 60): a poster that is not a movie poster
/// (`poster_origin` `candidate` or `thumbnail`) is fully visible in the tile and in the detail page header instead
/// of being cropped to portrait; `poster_attribution` is shown as image credit (author, license, page) on the detail page
/// and in the matching view.
///
/// Runs against the demo server with `DEMO_POSTER_ORIGIN=1` (demo server from 220baa8, `demo-poster.py --origin`):
/// tit-2006 candidate image 500x194 cut out with full credit, tit-2003 candidate image 500x281 with credit without
/// details, all others movie posters (`lookup`). Since demo server fa8a8ae (server session 64) also without the mock:
/// tit-2004 with an image from the film 640x360 (`thumbnail`, credit `converter`: "Image from the film", opaque
/// from edge to edge like tit-2003), tit-2005 without poster with `poster_reason` `image_photo` (placeholder, the reason
/// only in `get_view`).
///
/// Checked with numbers from `get_view`: for each fitted image the app reports how large it is in which frame
/// ("kandidat fitted 234×91 in 250×375 pt"). Fully visible means: the image is not larger than the frame and has the
/// aspect ratio of the pixels (cropped it would be 2:3).
///
///     DEMO_POSTER_ORIGIN=1 DEMO_PORT=8788 scripts/demo-server.sh --background
///     TEST_RUNNER_CINEVIA_POSTER_SERVER=http://127.0.0.1:8788 TEST_RUNNER_CINEVIA_TOKEN=demo \
///     xcodebuild test … -only-testing:<target>/PosterOriginTests
@MainActor
final class PosterOriginTests: XCTestCase {
    let port = 47_913
    let token = "t"

    override func setUp() async throws {
        continueAfterFailure = false
    }

    @discardableResult
    func control(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v2\(path)")!, timeoutInterval: 30)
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

    func elements() async throws -> [[String: Any]] {
        (try await control("GET", "/view"))["elements"] as? [[String: Any]] ?? []
    }

    /// `details` of an element as soon as `condition` holds (nil after the deadline: the element is missing or does not match)
    func details(_ id: String, seconds: Int = 30, _ condition: @escaping (String) -> Bool = { _ in true }) async throws -> String? {
        var last: String?
        for _ in 0..<(seconds * 2) {
            for e in try await elements() where e["id"] as? String == id {
                let d = e["details"] as? String ?? ""
                last = d
                if condition(d) { return d }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        let snapshot = (try? await control("GET", "/view")) ?? [:]
        print("POSTER \(id) last: \(last ?? "missing") · view \(snapshot.filter { $0.key != "elements" }) · "
              + "\((snapshot["elements"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.prefix(30))")
        return nil
    }

    func text(_ id: String) async throws -> String? {
        try await elements().first { $0["id"] as? String == id }?["text"] as? String
    }

    /// "… kandidat fitted 234×91 in 250×375 pt …" -> origin, image and frame in points
    static func fitting(_ s: String) -> (origin: String, image: CGSize, frame: CGSize)? {
        guard let m = s.firstMatch(of: /([a-z_]+) fitted (\d+)×(\d+) in (\d+)×(\d+) pt/),
              let b = Double(m.2), let h = Double(m.3), let rb = Double(m.4), let rh = Double(m.5) else { return nil }
        return (String(m.1), CGSize(width: b, height: h), CGSize(width: rb, height: rh))
    }

    /// Fully visible: within the frame, aspect ratio of the pixels (to 4 %, the app reports whole points), with margin at top and bottom
    func checkFitted(_ s: String, origin: String, pixel: CGSize, disk: Bool, _ location: String) {
        guard let e = Self.fitting(s) else { return XCTFail("\(location): no fitting in \"\(s)\"") }
        print("POSTER \(location): \(s)")
        XCTAssertEqual(e.origin, origin, location)
        XCTAssertGreaterThan(e.image.width, 20, "\(location): image has a width")
        XCTAssertGreaterThan(e.frame.width, 20, "\(location): frame reported")
        XCTAssertLessThanOrEqual(e.image.width, e.frame.width + 1, "\(location): not wider than the tile")
        XCTAssertLessThanOrEqual(e.image.height, e.frame.height + 1, "\(location): not taller than the tile")
        XCTAssertEqual(e.frame.width / e.frame.height, 2.0 / 3.0, accuracy: 0.03, "\(location): tile stays 2:3")
        XCTAssertEqual(e.image.width / e.image.height, pixel.width / pixel.height, accuracy: pixel.width / pixel.height * 0.04,
                       "\(location): aspect ratio of the image, so uncropped")
        XCTAssertLessThan(e.image.height, e.frame.height * 0.6, "\(location): landscape with margin at top and bottom")
        // Cut out, the image lies on a light plate with an 8 pt margin, otherwise it reaches from edge to edge
        XCTAssertEqual(e.image.width, e.frame.width - (disk ? 16 : 0), accuracy: 2, "\(location): width \(disk ? "with plate" : "from edge to edge")")
    }

    /// Open the detail page via the control API and wait until it is up (`path` ends with the title)
    func openItem(_ title: String) async throws {
        var last: [String: Any] = [:]
        for attempt in 0..<5 {
            try await control("POST", "/view", ["screen": "library"])
            last = try await control("POST", "/view", ["title_id": title])
            for _ in 0..<10 {
                let a = try await control("GET", "/view")
                if (a["path"] as? [String])?.last == "title:\(title)" { return }
                last = a
                try await Task.sleep(for: .milliseconds(300))
            }
            print("POSTER open \(title) attempt \(attempt + 1): \(last.filter { $0.key != "elements" })")
        }
        XCTFail("Detail page \(title) not opened: \(last.filter { $0.key != "elements" })")
    }

    func testPosterWithOriginAndCredit() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let posterServer = env["CINEVIA_POSTER_SERVER"], let serverToken = env["CINEVIA_TOKEN"] else {
            throw XCTSkip("CINEVIA_POSTER_SERVER and CINEVIA_TOKEN missing (DEMO_POSTER_ORIGIN=1 scripts/demo-server.sh)")
        }
        // Own demo server: tit-2006 is there as a suggestion with its candidate's id (other tests
        // confirm tit-2006 only on the shared demo server on 8799)
        let app = XCUIApplication()
        app.launchArguments = ["-app.home", "library", "-server", posterServer, "-server-token", serverToken, "-server-rights", "lesen,play,control,pflegen",
                               "-setup-hints", "off", "-control-port", String(port), "-control-token", token]
        app.launch()

        // 1. Tile: search for the title with a candidate image, the tile reports the fitted image
        var present = false
        for _ in 0..<40 where !present {
            present = (try? await elements())?.contains { ($0["id"] as? String)?.hasPrefix("title:") ?? false } ?? false
            if !present { try await Task.sleep(for: .seconds(1)) }
        }
        XCTAssertTrue(present, "Library with tiles")
        try await control("POST", "/view", ["search": "Kupfergarten"])
        let tile = try await details("poster_fitted") { $0.contains("tit-2006 kandidat fitted") && !$0.contains("tit-2006 kandidat fitted 0×0") }
        let line = try XCTUnwrap(tile, "Tile tit-2006 reports a fitted image").split(separator: "; ").first { $0.hasPrefix("tit-2006 ") }
        checkFitted(String(line ?? ""), origin: "candidate", pixel: CGSize(width: 500, height: 194), disk: true, "Tile tit-2006")
        // the second Kupfergarten (tit-2008) has a movie poster: not in the list of fitted ones
        XCTAssertFalse(tile?.contains("tit-2008") ?? true, "Movie poster fills the tile as before")
        try await control("POST", "/view", ["search": ""])

        // 2. Detail page with candidate image: fitted, image credit with author, license and page, also in the matching view
        try await openItem("tit-2006")
        let p6 = try await details("poster") { $0.contains("fitted") && !$0.contains("fitted 0×0") }
        XCTAssertTrue(try XCTUnwrap(p6, "Poster tit-2006 fitted").contains("present (500×194 px)"), "Image in full resolution: \(p6 ?? "")")
        checkFitted(p6 ?? "", origin: "candidate", pixel: CGSize(width: 500, height: 194), disk: true, "Detail tit-2006")
        let n6 = try await details("image_credits") { !$0.isEmpty }
        XCTAssertEqual(n6, "origin kandidat · source commons · urheber Mara Beispiel · lizenz CC BY-SA 4.0 · "
                       + "license_url https://creativecommons.org/licenses/by-sa/4.0 · "
                       + "page https://commons.wikimedia.org/wiki/File:Kupfergarten%20Logo.png")
        let t6 = try await text("image_credits") ?? ""
        for part in ["Mara Beispiel", "CC BY-SA 4.0", "Wikimedia Commons"] { XCTAssertTrue(t6.contains(part), "Image credit names \(part): \(t6)") }
        let z6 = try await details("image_credits_matching", seconds: 20) { !$0.isEmpty }
        XCTAssertEqual(z6, "commons.wikimedia.org/wiki/File:Kupfergarten Logo.png", "Image page readable in the matching view")
        // visible: the header is at the top of the page
        let lineInImage = app.descendants(matching: .any).matching(identifier: "image_credits").firstMatch
        XCTAssertTrue(lineInImage.waitForExistence(timeout: 10), "Image credit in the detail page header")
        XCTAssertTrue(lineInImage.label.contains("Mara Beispiel") && lineInImage.label.contains("Kupfergarten Logo.png"),
                      "VoiceOver reads author and page: \(lineInImage.label)")

        // 3. Candidate image, opaque, credit without details: edge to edge, reference to Commons, no page
        try await openItem("tit-2003")
        let p3 = try await details("poster") { $0.contains("fitted") && !$0.contains("fitted 0×0") }
        checkFitted(try XCTUnwrap(p3, "Poster tit-2003 fitted"), origin: "candidate", pixel: CGSize(width: 500, height: 281),
                         disk: false, "Detail tit-2003")
        let n3 = try await details("image_credits") { !$0.isEmpty }
        XCTAssertEqual(n3, "origin kandidat · source commons")
        let t3 = try await text("image_credits") ?? ""
        XCTAssertTrue(t3.contains("Wikimedia Commons"), "without details the credit names the source: \(t3)")

        // 4. Movie poster from matching: fills the frame as before, no credit without the server providing one
        try await openItem("tit-2001")
        let p1 = try await details("poster") { $0.hasPrefix("present (") }
        XCTAssertTrue(try XCTUnwrap(p1, "Poster tit-2001 loaded").hasSuffix("origin abgleich"), "Movie poster: \(p1 ?? "")")
        XCTAssertFalse(p1?.contains("fitted") ?? true)
        let noEvidence1 = try await elements().contains { $0["id"] as? String == "image_credits" }
        XCTAssertFalse(noEvidence1, "no image credit without poster_attribution")

        // 5. Image from the film (vorschaubild, demo server fa8a8ae): fitted without plate, credit "Image from the film"
        try await openItem("tit-2004")
        let p4 = try await details("poster") { $0.contains("fitted") && !$0.contains("fitted 0×0") }
        // iOS shrinks to tile size (630×354), tvOS does not: only the 16:9 landscape format counts
        let px4 = try XCTUnwrap(p4, "Poster tit-2004 fitted").firstMatch(of: /present \((\d+)×(\d+) px\)/)
        let aspect4 = (Double(px4?.1 ?? "0") ?? 0) / max(1, Double(px4?.2 ?? "1") ?? 1)
        XCTAssertEqual(aspect4, 16.0 / 9.0, accuracy: 0.03, "Image from the film in landscape: \(p4 ?? "")")
        checkFitted(p4 ?? "", origin: "thumbnail", pixel: CGSize(width: 640, height: 360), disk: false, "Detail tit-2004")
        let n4 = try await details("image_credits") { !$0.isEmpty }
        XCTAssertEqual(n4, "origin vorschaubild · source transcoder")
        let t4 = try await text("image_credits") ?? ""
        XCTAssertTrue(["Image from the film", "Image from the film"].contains(t4), "Converter credit: \(t4)")

        // 6. No poster, reason from the server (poster_reason): placeholder, no credit, the reason is in the view
        try await openItem("tit-2005")
        // Even if a movie poster is still on disk (shared server ID of the demo servers: tit-2005 has one there),
        // the app asks again and shows the placeholder
        let p5 = try await details("poster") { $0.contains("grund ") && !$0.hasPrefix("present (") }
        XCTAssertTrue(try XCTUnwrap(p5, "Poster tit-2005 with reason, without image").hasSuffix("reason image_photo"), "poster_reason: \(p5 ?? "")")
        let noEvidence5 = try await elements().contains { $0["id"] as? String == "image_credits" }
        XCTAssertFalse(noEvidence5, "no image credit without poster")
    }
}

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import CineviaEngine

/// Mock of the server for `format=images`: schedule as JSON and PNG per number, counts requests and how many run at
/// the same time. `delay` delays every image request, `broken` answers with 404 for these numbers.
actor ImageMock {
    let schedule: Data
    var requests: [String] = []
    var concurrent = 0
    var atMost = 0
    let delay: Duration
    let broken: Set<Int>
    let isScheduleBroken: Bool
    /// This many times the schedule answers with 503 subtitle_being_read (server is still reading the image), then normally
    var beingRead = 0

    static let root = URL(string: "https://server.test:8443/api/v2/files/dat-7/subtitles/3?format=images")!

    init(items: [(Double, Double, Bool)], delay: Duration = .milliseconds(30), broken: Set<Int> = [],
         isScheduleBroken: Bool = false, beingRead: Int = 0) {
        self.beingRead = beingRead
        var list: [[String: Any]] = []
        for (i, e) in items.enumerated() {
            var d: [String: Any] = ["number": i, "start": e.0, "end": e.1, "image": "/api/v2/files/dat-7/subtitles/3/images/\(i)",
                                    "x": 100 + i, "y": 400, "width": 40, "height": 10]
            if e.2 { d["forced"] = true }
            list.append(d)
        }
        schedule = try! JSONSerialization.data(withJSONObject: ["track": 3, "resolution": ["width": 720, "height": 576], "items": list])
        self.delay = delay
        self.broken = broken
        self.isScheduleBroken = isScheduleBroken
    }

    func fetch(_ url: URL) async throws -> Data {
        requests.append(url.path + (url.query.map { "?" + $0 } ?? ""))
        if url.path.hasSuffix("/subtitles/3") {
            if isScheduleBroken { throw URLError(.badServerResponse, userInfo: ["status": 406]) }
            if beingRead > 0 {
                beingRead -= 1
                throw ServerSubtitleBeingRead(percent: 40 + beingRead, before: 0, retryAfter: 0.05)
            }
            return schedule
        }
        concurrent += 1
        atMost = max(atMost, concurrent)
        try? await Task.sleep(for: delay)
        concurrent -= 1
        let n = Int(url.lastPathComponent) ?? -1
        if broken.contains(n) { throw URLError(.badServerResponse, userInfo: ["status": 404]) }
        return Self.png(width: 40, height: 10)
    }

    var imageRequests: [String] { requests.filter { $0.contains("/images/") } }

    nonisolated var fetcher: ServerBitmapSubtitleTrack.Fetcher { { url in try await self.fetch(url) } }

    static func png(width: Int, height: Int) -> Data {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 2, y: 2, width: width - 4, height: height - 4))
        let d = NSMutableData()
        let target = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(target, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(target)
        return d as Data
    }
}

@Suite("Bitmap subtitles from the server")
struct ServerBitmapSubtitleTests {
    /// 40 entries of 1 s each, gap of 0.2 s in between; number 5 forced
    static func plan() -> [(Double, Double, Bool)] {
        var r: [(Double, Double, Bool)] = []
        for i in 0..<40 {
            let start = Double(i) * 1.2
            r.append((start, start + 1, i == 5))
        }
        return r
    }

    func waitFor(_ condition: () async -> Bool) async {
        for _ in 0..<200 where !(await condition()) { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func readSchedule() throws {
        let json = #"{"track":5,"resolution":{"width":720,"height":576},"items":[{"number":0,"start":62.48,"end":65.2,"image":"/api/v2/files/dat-0042/subtitles/5/images/0","x":188,"y":478,"width":344,"height":62},{"number":2,"start":66.04,"end":68.36,"image":"/api/v2/files/dat-0042/subtitles/5/images/2","x":152,"y":446,"width":416,"height":94,"forced":true}]}"#
        let p = try JSONDecoder().decode(ServerBitmapSchedule.self, from: Data(json.utf8))
        #expect(p.resolution == .init(width: 720, height: 576))
        #expect(p.items.map(\.number) == [0, 2])
        #expect(p.items[1].forced == true && p.items[0].forced == nil)
        #expect(ServerBitmapSubtitleTrack.index(p.items, at: 63, onlyForced: false) == 0)
        #expect(ServerBitmapSubtitleTrack.index(p.items, at: 65.5, onlyForced: false) == nil)   // gap
        #expect(ServerBitmapSubtitleTrack.index(p.items, at: 63, onlyForced: true) == nil)
        #expect(ServerBitmapSubtitleTrack.index(p.items, at: 67, onlyForced: true) == 1)
        #expect(ServerBitmapSubtitleTrack.index(p.items, at: 10, onlyForced: false) == nil)
    }

    @Test func imageOnlyAfterLoading() async throws {
        let a = ImageMock(items: Self.plan())
        let s = ServerBitmapSubtitleTrack(schedule: ImageMock.root, fetch: a.fetcher)
        #expect(s.image(at: 0.5) == nil)
        s.start()
        await waitFor { s.schedule != nil }
        #expect(s.statsSnapshot.schedule == "ready" && s.statsSnapshot.items == 40 && s.statsSnapshot.forcedCount == 1)
        #expect(s.image(at: 0.5) == nil)          // not loaded yet
        s.preload(fromPoint: 0.5)
        await waitFor { s.image(at: 0.5) != nil }
        let b = try #require(s.image(at: 0.5))
        #expect(b.frame == CGRect(x: 100, y: 400, width: 40, height: 10))
        #expect(b.canvas == CGSize(width: 720, height: 576))
        #expect(b.image.width == 40 && b.image.height == 10)
        #expect(b.time == Nanoseconds.from(seconds: 0))
        #expect(s.image(at: 1.1) == nil)          // gap between two entries
        // Image paths resolved relative to the server root, token path as for the schedule
        let paths = await a.requests
        #expect(paths.first == "/api/v2/files/dat-7/subtitles/3?format=images")
        #expect(paths.contains("/api/v2/files/dat-7/subtitles/3/images/0"))
    }

    @Test func atMostTwoInFlightAndLimitedMemory() async throws {
        let a = ImageMock(items: Self.plan(), delay: .milliseconds(40))
        let s = ServerBitmapSubtitleTrack(schedule: ImageMock.root, fetch: a.fetcher)
        s.start()
        await waitFor { s.schedule != nil }
        // Playback in 0.1 s steps over 40 entries (48 s), like the engine's clock (faster)
        var t = 0.0
        var missed: Set<Int> = []
        while t < 47 {
            s.preload(fromPoint: t)
            if let i = ServerBitmapSubtitleTrack.index(s.schedule!.items, at: t, onlyForced: false), s.image(at: t) == nil { missed.insert(i) }
            #expect(s.statsSnapshot.inFlightCount <= ServerBitmapSubtitleTrack.concurrent)
            #expect(s.statsSnapshot.cacheCount <= ServerBitmapSubtitleTrack.limit)
            try await Task.sleep(for: .milliseconds(12))
            t += 0.1
        }
        #expect(await a.atMost <= 2)
        #expect(s.statsSnapshot.maxInFlight <= 2)
        // every image fetched exactly once, none twice
        let images = await a.imageRequests
        #expect(Set(images).count == images.count)
        #expect(images.count >= 38)
        // only the first image comes late (it is only requested in time), after that the preloading is ahead
        #expect(missed.subtracting([0]).isEmpty, "missed \(missed.sorted())")
    }

    @Test func forcedOnlyAndPrerollLimit() async throws {
        let a = ImageMock(items: Self.plan())
        let s = ServerBitmapSubtitleTrack(schedule: ImageMock.root, fetch: a.fetcher)
        s.start()
        await waitFor { s.schedule != nil }
        s.preload(fromPoint: 0, onlyForced: true)
        await waitFor { s.statsSnapshot.imagesLoaded == 1 && s.statsSnapshot.inFlightCount == 0 }
        // only number 5 is forced: exactly this image fetched
        #expect(await a.imageRequests == ["/api/v2/files/dat-7/subtitles/3/images/5"])
        #expect(s.image(at: 6.5, onlyForced: true) != nil)
        #expect(s.image(at: 0.5, onlyForced: true) == nil)
        // without restriction one call fetches at most two, after loading up to the preroll of four
        s.preload(fromPoint: 20)
        #expect(s.statsSnapshot.inFlightCount == 2)
        await waitFor { s.statsSnapshot.inFlightCount == 0 }
        s.preload(fromPoint: 20)
        await waitFor { s.statsSnapshot.inFlightCount == 0 }
        s.preload(fromPoint: 20)
        #expect(s.statsSnapshot.inFlightCount == 0)
        #expect(await a.imageRequests.count == 1 + ServerBitmapSubtitleTrack.leadIn)
    }

    @Test func errorAtMostTwice() async throws {
        let a = ImageMock(items: Self.plan(), delay: .milliseconds(1), broken: [0])
        let s = ServerBitmapSubtitleTrack(schedule: ImageMock.root, fetch: a.fetcher)
        s.start()
        await waitFor { s.schedule != nil }
        for _ in 0..<6 {
            s.preload(fromPoint: 0.2)
            await waitFor { s.statsSnapshot.inFlightCount == 0 }
        }
        let null = await a.imageRequests.filter { $0.hasSuffix("/images/0") }
        #expect(null.count == 2)
        #expect(s.statsSnapshot.failure == 2)
        #expect(s.image(at: 0.2) == nil)

        let b = ImageMock(items: Self.plan(), isScheduleBroken: true)
        let k = ServerBitmapSubtitleTrack(schedule: ImageMock.root, fetch: b.fetcher)
        k.start()
        await waitFor { k.statsSnapshot.schedule != "loading" }
        #expect(k.statsSnapshot.schedule == "error: HTTP 406")
        k.preload(fromPoint: 0)
        #expect(await b.imageRequests.isEmpty)
    }

    @Test("Engine: add track, select, image at playback time", .enabled(if: TestData.present))
    @MainActor
    func engineShowsServerImage() async throws {
        var seconds: [(Double, Double, Bool)] = []
        for i in 0..<60 { seconds.append((Double(i), Double(i) + 0.9, false)) }
        let a = ImageMock(items: seconds, delay: .milliseconds(5))
        let e = PlaybackEngine()
        e.open(url: TestData.url("h264_aac.mkv"))
        for _ in 0..<200 where e.state != .paused && e.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        let before = e.tracks.count
        let n = e.addServerSubtitles([.init(track: 3, format: "vobsub", language: "ger", schedule: ImageMock.root)], fetch: a.fetcher)
        #expect(n == [PlaybackEngine.serverSubtitleBase + 3])
        #expect(e.tracks.count == before + 1)
        let t = try #require(e.tracks.last)
        #expect(t.isServerImages && t.isPlayable && t.kind == "subtitle" && t.codec == "VobSub" && t.detail.hasPrefix("Image"))
        // Without selection nothing is loaded (easy on the Pi)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await a.requests.isEmpty)
        e.selectSubtitleTrack(n[0])
        e.seek(to: 2.3)
        for _ in 0..<200 where e.isSeeking { try await Task.sleep(for: .milliseconds(20)) }
        e.play()
        // The jump is only queued: until it starts, isSeeking is still false and the image of second 0 may be showing
        for _ in 0..<150 where (e.subtitleImage?.time.seconds ?? 0) < 2 { try await Task.sleep(for: .milliseconds(20)) }
        let b = try #require(e.subtitleImage)
        // Engine time base: the image belongs to the current second
        #expect(abs(b.time.seconds - e.currentTime.rounded(.down)) <= 1)
        #expect(b.canvas == CGSize(width: 720, height: 576))
        let d = await e.diagnostics()
        #expect(d.subtitleSource == "Server images")
        #expect(d.serverSubtitles?.schedule == "ready")
        #expect((d.serverSubtitles?.maxInFlight ?? 9) <= 2)
        // Offset: +1 s shows the image of the second before
        // Under load (evidence4-engine-3, load 56) the image was off from `expected`: `currentTime` follows the periodic tick
        // and lags behind the clock, and `pause()` only sets the rate on the clock queue. The engine picks the image by
        // the clock (`clockTime()`), so wait here until the clock stands still and compute `expected` from the clock
        e.pause()
        var now = await e.diagnostics().time
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(30))
            let t = await e.diagnostics().time
            if t == now { break }
            now = t
        }
        e.setSubtitleOffset(1)
        let expected = (now - 1).rounded(.down)
        for _ in 0..<100 where e.subtitleImage.map({ abs($0.time.seconds - expected) >= 0.01 }) ?? false {
            try await Task.sleep(for: .milliseconds(20))
        }
        if let b2 = e.subtitleImage { #expect(abs(b2.time.seconds - expected) < 0.01) }
        // Off: no image anymore
        e.selectSubtitleTrack(nil)
        #expect(e.subtitleImage == nil)
        e.close()
    }

    @Test("Engine: unplayable own track is replaced by the server track")
    @MainActor
    func replace() async throws {
        let e = PlaybackEngine()
        // without an open file: no own track 3, so a new number
        let n = e.addServerSubtitles([.init(track: 3, format: "pgs", language: "eng", schedule: ImageMock.root, replaces: 3)],
                                     fetch: ImageMock(items: []).fetcher)
        #expect(n == [PlaybackEngine.serverSubtitleBase + 3])
        #expect(e.tracks.first?.detail == "Image (PGS, from server)")
    }

    /// 503 subtitle_being_read (server 0.3.0 reads bitmap tracks from disc images the first time): the track waits
    /// with progress, asks again after Retry-After and is ready afterwards; deselected it stops asking.
    @Test func beingReadWaitsAndAsksAgain() async throws {
        let a = ImageMock(items: [(1, 2, false)], beingRead: 2)
        let track = ServerBitmapSubtitleTrack(schedule: ImageMock.root, fetch: a.fetcher)
        track.start()
        try await Task.sleep(for: .milliseconds(20))
        let w = track.statsSnapshot
        #expect(w.schedule.hasPrefix("being read"), "\(w.schedule)")
        #expect(track.beingRead != nil)
        track.start()   // second call while waiting: no second loop
        for _ in 0..<100 where track.schedule == nil { try await Task.sleep(for: .milliseconds(10)) }
        let s = track.statsSnapshot
        #expect(s.schedule == "ready")
        #expect(s.beingReadRequests == 2)
        #expect(s.beingReadPercent == nil)
        #expect(await a.requests.filter { $0.hasSuffix("format=images") }.count == 3)
        // Deselected: no further requests
        let b = ImageMock(items: [(1, 2, false)], beingRead: 1000)
        let second = ServerBitmapSubtitleTrack(schedule: ImageMock.root, fetch: b.fetcher)
        second.start()
        try await Task.sleep(for: .milliseconds(120))
        second.stop()
        let n = await b.requests.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(await b.requests.count <= n + 1)
    }

    @Test func beingReadFromResponse() {
        let data = try! JSONSerialization.data(withJSONObject: [
            "type": "about:blank", "status": 503, "code": "subtitle_being_read", "detail_code": "subtitle_being_read",
            "detail_values": ["file_id": "dat-215", "percent": 42, "before": 1]])
        let w = ServerSubtitleBeingRead.off(status: 503, header: ["Retry-After": "30"], data: data)
        #expect(w == ServerSubtitleBeingRead(percent: 42, before: 1, retryAfter: 30))
        #expect(ServerSubtitleBeingRead.off(status: 503, header: [:], data: data)?.retryAfter == 5)
        #expect(ServerSubtitleBeingRead.off(status: 500, header: [:], data: data) == nil)
        let different = try! JSONSerialization.data(withJSONObject: ["code": "too_many_requests"])
        #expect(ServerSubtitleBeingRead.off(status: 503, header: [:], data: different) == nil)
    }

}

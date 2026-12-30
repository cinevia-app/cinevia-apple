import Foundation
import Testing
@testable import CineviaEngine

/// File in motion (task Engine 26, item 2): `503 file_moving` with `Retry-After` waits and reads the same range
/// again; a `404` afterwards is final; after the deadline the error comes through.
@Suite("File in motion", .serialized)
struct FileMotionTests {
    /// Responds in turn with the statuses from `episode` (503 = file_moving), then with 206
    final class URLStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var episode: [Int] = []
        nonisolated(unsafe) static var always: Int?
        nonisolated(unsafe) static var retry = "1"
        nonisolated(unsafe) static var requests: [String] = []
        static let lock = NSLock()
        static let content = Data((0..<4096).map { UInt8($0 % 241) })

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        static func problem(_ status: Int) -> (Data, [String: String]) {
            if status == 503 {
                let j = #"{"type":"about:blank","title":"Service Unavailable","status":503,"code":"source_unreachable","#
                    + #""detail":"File dat-1 is no longer at its path","detail_code":"file_moving","#
                    + #""detail_values":{"file_id":"dat-1","seconds":62}}"#
                return (Data(j.utf8), ["Content-Type": "application/problem+json", "Retry-After": retry])
            }
            let j = #"{"type":"about:blank","title":"Not Found","status":404,"code":"not_found","detail_code":"file_missing"}"#
            return (Data(j.utf8), ["Content-Type": "application/problem+json"])
        }

        override func startLoading() {
            let st: Int? = Self.lock.withLock {
                Self.requests.append(request.value(forHTTPHeaderField: "Range") ?? "-")
                if let i = Self.always { return i }
                return Self.episode.isEmpty ? nil : Self.episode.removeFirst()
            }
            if let st {
                let (d, header) = Self.problem(st)
                let a = HTTPURLResponse(url: request.url!, statusCode: st, httpVersion: "HTTP/1.1", headerFields: header)!
                client?.urlProtocol(self, didReceive: a, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: d)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            // without Range (folder listing, small file, subtitles): everything with 200
            let r = request.value(forHTTPHeaderField: "Range") ?? ""
            let parts = r.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            let from = parts.first ?? 0, to = min(parts.count > 1 ? parts[1] : Self.content.count - 1, Self.content.count - 1)
            let header = r.isEmpty ? [:] : ["Content-Range": "bytes \(from)-\(to)/\(Self.content.count)"]
            let a = HTTPURLResponse(url: request.url!, statusCode: header.isEmpty ? 200 : 206, httpVersion: "HTTP/1.1", headerFields: header)!
            client?.urlProtocol(self, didReceive: a, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.content.subdata(in: from..<(to + 1)))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        static func prepare(_ f: [Int], always i: Int? = nil, retry r: String = "1") {
            lock.withLock { episode = f; always = i; retry = r; requests = [] }
        }
    }

    static func session() -> URLSession {
        let k = URLSessionConfiguration.ephemeral
        k.protocolClasses = [URLStub.self]
        return URLSession(configuration: k)
    }

    static func source() -> HTTPByteSource {
        HTTPByteSource(url: URL(string: "http://mock.invalid/api/v2/files/dat-1/stream")!, session: session())
    }

    /// Shorten the server's wait times (1 s) to 50 ms
    static func ready(deadline: Double = 5) -> FileMotion {
        let b = FileMotion.shared
        b.reset()
        b.factor = 0.05
        b.deadline = deadline
        return b
    }

    static func cleanup() {
        FileMotion.shared.factor = 1
        FileMotion.shared.deadline = 300
    }

    @Test("Read response: Retry-After before detail_values.seconds, limits, other 503s not")
    func readFile() {
        let (d, _) = URLStub.problem(503)
        #expect(FileInMotion.off(status: 503, header: ["Retry-After": "7"], data: d) == FileInMotion(retryAfter: 7, fileID: "dat-1"))
        #expect(FileInMotion.off(status: 503, header: ["retry-after": 30], data: d)?.retryAfter == 30)
        // without header: detail_values.seconds
        #expect(FileInMotion.off(status: 503, header: [:], data: d)?.retryAfter == 62)
        // Limits 1 … 120 s
        #expect(FileInMotion.off(status: 503, header: ["Retry-After": "0"], data: d)?.retryAfter == 1)
        #expect(FileInMotion.off(status: 503, header: ["Retry-After": "900"], data: d)?.retryAfter == 120)
        // neither header nor value: 10 s
        let without = Data(#"{"status":503,"code":"file_moving"}"#.utf8)
        #expect(FileInMotion.off(status: 503, header: [:], data: without) == FileInMotion(retryAfter: 10))
        // other code, other status, no JSON
        #expect(FileInMotion.off(status: 503, header: [:], data: Data(#"{"code":"subtitle_being_read"}"#.utf8)) == nil)
        #expect(FileInMotion.off(status: 404, header: [:], data: d) == nil)
        #expect(FileInMotion.off(status: 503, header: [:], data: Data()) == nil)
    }

    @Test("Address: file and path")
    func address() {
        let u = URL(string: "https://pi:48443/api/v2/files/dat-9/content/BDMV%2FSTREAM%2F00800.m2ts?access=x")!
        #expect(FileMotion.fileID(u) == "dat-9")
        #expect(FileMotion.method(u) == "content")
        #expect(FileMotion.method(URL(string: "https://pi/api/v2/files/dat-9/subtitles/10001?format=webvtt")!) == "subtitles")
        #expect(FileMotion.fileID(URL(string: "http://x/film.mkv")!) == nil)
    }

    @Test("503 twice, then continue: same range, data correct, state counts")
    func next() async throws {
        let b = Self.ready()
        defer { Self.cleanup() }
        URLStub.prepare([503, 503])
        final class SeenState: @unchecked Sendable { var waiting = 0; let lock = NSLock() }
        let g = SeenState()
        let id = b.observe { s in if s.waiting { g.lock.withLock { g.waiting += 1 } } }
        defer { b.forget(id) }
        let beginning = Date()
        let d = try await Self.source().read(at: 1000, count: 100)
        #expect(d == URLStub.content.subdata(in: 1000..<1100))
        let requests = URLStub.lock.withLock { URLStub.requests }
        #expect(requests == ["bytes=1000-1099", "bytes=1000-1099", "bytes=1000-1099"])
        // waited 50 ms twice, no loop
        #expect(Date().timeIntervalSince(beginning) >= 0.09)
        let s = b.current
        #expect(!s.waiting)
        #expect(s.responses == 2)
        #expect(s.next == 1 && s.method == 0 && s.givenUp == 0)
        #expect(s.lastExit == .next)
        #expect(s.file == "dat-1")
        #expect(s.paths == ["stream": 2])
        #expect(s.nextAttempt == nil)
        #expect(g.lock.withLock { g.waiting } == 2)
    }

    @Test("503, then 404: final (gone), no further attempt")
    func method() async throws {
        let b = Self.ready()
        defer { Self.cleanup() }
        URLStub.prepare([503, 404])
        do {
            _ = try await Self.source().read(at: 0, count: 10)
            Issue.record("404 expected")
        } catch let ByteSourceError.http(status, _, code) {
            #expect(status == 404)
            #expect(code == "file_missing")
        }
        #expect(URLStub.lock.withLock { URLStub.requests.count } == 2)
        let s = b.current
        #expect(s.method == 1 && s.next == 0)
        #expect(s.lastExit == .method)
        #expect(!s.waiting)
    }

    @Test("Gone for one reader counts at once, even while others still wait, and stays when those are cancelled")
    func goneWhileOthersWait() {
        let b = FileMotion()
        let playback = b.begin(method: "stream"), ahead = b.begin(method: "stream")
        _ = playback.next(FileInMotion(retryAfter: 1, fileID: "dat-1"), file: nil)
        _ = ahead.next(FileInMotion(retryAfter: 60, fileID: "dat-1"), file: nil)
        playback.end(.method)
        #expect(b.current.lastExit == .method && b.current.lastEnd != nil && b.current.waiting)
        ahead.end(nil)
        #expect(b.current.lastExit == .method && !b.current.waiting && b.current.method == 1)
    }

    @Test("404 without motion does not count as motion")
    func withoutMotion() async throws {
        let b = Self.ready()
        defer { Self.cleanup() }
        URLStub.prepare([404])
        await #expect(throws: ByteSourceError.self) { _ = try await Self.source().read(at: 0, count: 10) }
        #expect(b.current == FileMotion.Status())
    }

    @Test("After the deadline 503 file_moving comes through")
    func deadline() async throws {
        Timing.observe()
        let b = Self.ready(deadline: 0.3)
        defer { Self.cleanup() }
        URLStub.prepare([], always: 503)
        let beginning = Date()
        do {
            _ = try await Self.source().read(at: 0, count: 10)
            Issue.record("503 expected")
        } catch let ByteSourceError.http(status, _, code) {
            #expect(status == 503)
            #expect(code == FileInMotion.code)
        }
        let duration = Date().timeIntervalSince(beginning)
        #expect(duration >= 0.25 && duration < 3)
        let n = URLStub.lock.withLock { URLStub.requests.count }
        // 50 ms interval with a 0.3 s deadline: about 7 requests, no loop; under load at least 2 (like reconnection)
        #expect(n >= Int(Timing.limit(4, underLoad: 2)) && n <= 9, "\(n) requests, \(Timing.loadText)")
        #expect(b.current.givenUp == 1)
        #expect(b.current.lastExit == .givenUp)
    }

    @Test("Cancellation while waiting does not count and releases the state")
    func isCancellation() async throws {
        let b = Self.ready(deadline: 300)
        defer { Self.cleanup() }
        b.factor = 1
        URLStub.prepare([], always: 503, retry: "30")
        let q = Self.source()
        let t = Task { try await q.read(at: 0, count: 10) }
        for _ in 0..<100 where !b.current.waiting { try await Task.sleep(for: .milliseconds(20)) }
        #expect(b.current.waiting)
        // The server said 30 s: next attempt correspondingly far away
        #expect((b.current.nextAttempt?.timeIntervalSinceNow ?? 0) > 20)
        t.cancel()
        _ = await t.result
        let s = b.current
        #expect(!s.waiting)
        #expect(s.next == 0 && s.method == 0 && s.givenUp == 0)
        #expect(s.lastExit == nil)
    }

    @Test("Disc content: folder listing and small file wait as well; 404 afterwards means not there")
    func content() async throws {
        let b = Self.ready()
        defer { Self.cleanup() }
        let p = ContentFileProvider(root: URL(string: "http://mock.invalid/api/v2/files/dat-1/content/")!, session: Self.session())
        URLStub.prepare([503])
        let d = try await p.contents(of: "BDMV/index.bdmv")
        #expect(d == URLStub.content)
        #expect(b.current.paths == ["content": 1])
        #expect(b.current.next == 1)
        URLStub.prepare([503, 404])
        #expect(try await p.contents(of: "BDMV/index.bdmv") == nil)
        #expect(b.current.method == 1)
    }

    @Test("Subtitle fetcher waits; 404 afterwards is final")
    func subtitles() async throws {
        let b = Self.ready()
        defer { Self.cleanup() }
        let u = URL(string: "http://mock.invalid/api/v2/files/dat-1/subtitles/10001?format=webvtt")!
        URLStub.prepare([503, 503])
        let d = try await ServerBitmapSubtitleTrack.fetch(u, header: [:], session: Self.session())
        #expect(d == URLStub.content)
        #expect(b.current.paths == ["subtitles": 2])
        URLStub.prepare([503, 404])
        await #expect(throws: URLError.self) { _ = try await ServerBitmapSubtitleTrack.fetch(u, header: [:], session: Self.session()) }
        #expect(b.current.lastExit == .method)
    }
}

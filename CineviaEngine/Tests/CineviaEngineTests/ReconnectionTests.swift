import Foundation
import Testing
@testable import CineviaEngine

/// Server gone and back (task Engine 12, item 1): `HTTPByteSource` reconnects with backoff and reads the same
/// range; after the deadline the error comes through; 404 is not retried.
@Suite("Reconnection", .serialized)
struct ReconnectionTests {
    /// Answers the first `failures` requests with a connection error or `status`, then with 206
    final class URLStub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var failures = 0
        nonisolated(unsafe) static var status = 0
        nonisolated(unsafe) static var requests: [String] = []
        static let lock = NSLock()
        static let content = Data((0..<4096).map { UInt8($0 % 251) })

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let (n, st) = Self.lock.withLock { () -> (Int, Int) in
                Self.requests.append(request.value(forHTTPHeaderField: "Range") ?? "-")
                return (Self.requests.count, Self.status)
            }
            if n <= Self.lock.withLock({ Self.failures }) {
                if st > 0 {
                    let a = HTTPURLResponse(url: request.url!, statusCode: st, httpVersion: "HTTP/1.1", headerFields: [:])!
                    client?.urlProtocol(self, didReceive: a, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocolDidFinishLoading(self)
                } else {
                    client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                }
                return
            }
            let r = request.value(forHTTPHeaderField: "Range") ?? "bytes=0-0"
            let parts = r.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            let from = parts[0], to = min(parts[1], Self.content.count - 1)
            let a = HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Range": "bytes \(from)-\(to)/\(Self.content.count)"])!
            client?.urlProtocol(self, didReceive: a, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.content.subdata(in: from..<(to + 1)))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        static func prepare(failures f: Int, status s: Int = 0) {
            lock.withLock { failures = f; status = s; requests = [] }
        }
    }

    static func source() -> HTTPByteSource {
        let k = URLSessionConfiguration.ephemeral
        k.protocolClasses = [URLStub.self]
        return HTTPByteSource(url: URL(string: "http://mock.invalid/api/v2/files/dat-1/stream")!, session: URLSession(configuration: k))
    }

    @Test("Connection refused, then back: same range, data correct")
    func recovered() async throws {
        let network = NetworkReconnect.shared
        network.reset()
        network.distances = [0.05, 0.1]
        // Data and requests are checked, not the deadline: under the parallel suite the second attempt (0.05 s) only ran
        // after more than 5 s of wall clock, and the test gave up (26.11.2026, check run 53, engine-1/-2 logs)
        network.deadline = 30
        defer { network.distances = [1, 2, 4, 8, 16]; network.deadline = 60 }
        URLStub.prepare(failures: 3)
        let d = try await Self.source().read(at: 1000, count: 100)
        #expect(d == URLStub.content.subdata(in: 1000..<1100))
        let requests = URLStub.lock.withLock { URLStub.requests }
        #expect(requests.count == 4)
        #expect(Set(requests) == ["bytes=1000-1099"])
        let s = network.current
        #expect(!s.isConnecting)
        #expect(s.attempts == 3)
        #expect(s.reconnected == 1)
    }

    @Test("503 counts as transient, 404 does not")
    func status() async throws {
        let network = NetworkReconnect.shared
        network.reset()
        network.distances = [0.05]
        network.deadline = 5
        defer { network.distances = [1, 2, 4, 8, 16]; network.deadline = 60 }
        URLStub.prepare(failures: 2, status: 503)
        _ = try await Self.source().read(at: 0, count: 10)
        #expect(URLStub.lock.withLock { URLStub.requests.count } == 3)

        URLStub.prepare(failures: 2, status: 404)
        await #expect(throws: ByteSourceError.self) { _ = try await Self.source().read(at: 0, count: 10) }
        #expect(URLStub.lock.withLock { URLStub.requests.count } == 1)
    }

    @Test("Time in the background does not count toward the deadline")
    func away() {
        final class Clock: @unchecked Sendable { var now = 100.0 }
        let c = Clock(), n = NetworkReconnect(uptime: { c.now })
        let start = n.activeTime
        c.now += 5
        n.setAway(true); n.setAway(true)
        c.now += 600
        #expect(n.activeTime - start == 5)
        n.setAway(false); n.setAway(false)
        c.now += 7
        #expect(n.activeTime - start == 12)
        n.setAway(true)
        c.now += 60
        n.setAway(false)
        #expect(n.activeTime - start == 12)
    }

    @Test("Longer in the background than the deadline: the same range is read afterwards")
    func backFromBackground() async throws {
        let network = NetworkReconnect.shared
        network.reset()
        network.distances = [0.05]
        network.deadline = 0.6
        defer { network.setAway(false); network.distances = [1, 2, 4, 8, 16]; network.deadline = 60 }
        URLStub.prepare(failures: 1000)
        network.setAway(true)
        let read = Task { try await Self.source().read(at: 1000, count: 100) }
        try await Task.sleep(for: .seconds(1.5))
        URLStub.lock.withLock { URLStub.failures = URLStub.requests.count + 1 }
        network.setAway(false)
        #expect(try await read.value == URLStub.content.subdata(in: 1000..<1100))
    }

    /// Here and not with the jumps: it stops the shared deadline clock, and this suite runs one test at a time
    @Test("Leaving the app pauses, afterwards the film waits at the same position") @MainActor
    func backgroundAndBack() async throws {
        let url = try await CodedFilm.make(seconds: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        let e = PlaybackEngine()
        defer { e.close() }
        e.open(url: url)
        e.play()
        for _ in 0..<200 where e.currentTime < 1.5 { try await Task.sleep(for: .milliseconds(50)); if e.state == .paused { e.play() } }
        #expect(e.state == .playing)
        e.enterForeground()   // never away: no effect
        #expect(e.state == .playing)
        e.enterBackground()
        let position = e.currentTime
        #expect(e.state == .paused && position >= 1.5)
        try await Task.sleep(for: .seconds(1))
        e.enterForeground()
        try await Task.sleep(for: .seconds(1.5))
        #expect(e.state == .paused && abs(e.currentTime - position) < 0.3)
        e.play()
        for _ in 0..<100 where e.currentTime < position + 1 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(e.state == .playing && e.currentTime >= position + 1)
    }

    @Test("After the deadline the error comes through")
    func givenUp() async throws {
        Timing.observe()
        let network = NetworkReconnect.shared
        network.reset()
        network.distances = [0.1]
        network.deadline = 0.5
        defer { network.distances = [1, 2, 4, 8, 16]; network.deadline = 60 }
        URLStub.prepare(failures: 1000)
        let beginning = Date()
        await #expect(throws: URLError.self) { _ = try await Self.source().read(at: 0, count: 10) }
        let duration = Date().timeIntervalSince(beginning)
        #expect(duration >= 0.45 && duration < 3)
        let n = URLStub.lock.withLock { URLStub.requests.count }
        // interval 0.1 s with a 0.5 s deadline: about 6 attempts, no loop. On a busy machine every attempt runs later
        // and fewer fit into the deadline: then at least 2 (the upper limit stays)
        #expect(n >= Int(Timing.limit(4, underLoad: 2)) && n <= 8, "\(n) attempts, \(Timing.loadText)")
        #expect(network.current.givenUp == 1)
    }

    @Test("Cancellation does not count as transient")
    func isCancellation() {
        #expect(!NetworkReconnect.temporary(CancellationError()))
        #expect(!NetworkReconnect.temporary(URLError(.cancelled)))
        #expect(NetworkReconnect.temporary(URLError(.networkConnectionLost)))
        #expect(NetworkReconnect.temporary(URLError(.timedOut)))
    }
}

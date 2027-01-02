import CineviaProtocol
import Foundation
import Testing
@testable import CineviaControl

/// 429 with Retry-After (the server's request limit since session 17): wait, retry at most twice, never loop.
@Suite("Request limit", .serialized)
struct RateLimitTests {
    @Test func readRetryAfter() {
        #expect(RequestLimit.waitSeconds("2") == 2)
        #expect(RequestLimit.waitSeconds("0.5") == 0.5)
        #expect(RequestLimit.waitSeconds(nil) == 1)
        #expect(RequestLimit.waitSeconds("nonsense") == 1)
        #expect(RequestLimit.waitSeconds("-3") == 0)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        #expect(abs(RequestLimit.waitSeconds(f.string(from: now.addingTimeInterval(7)), now: now) - 7) < 1)
    }

    @Test func waitsAndRetries() async throws {
        await RequestLimit.shared.reset()
        let m = try MockLibrary()
        try await m.start()
        defer { m.stop() }
        m.limit(2, retryAfter: "1")
        let c = LibraryClient(address: m.address, fingerprint: m.fingerprint)
        let t0 = Date()
        let a = try await c.json(ServerDetails.self, "GET", "/server")
        #expect(a.last?.iowaitPercent == 95)
        let z = m.requests
        #expect(z.count == 3)                                    // two rejections, then through
        #expect(Date().timeIntervalSince(t0) >= 1.9)             // waited 1 s each
        if z.count == 3 { #expect(z[1].timeIntervalSince(z[0]) >= 0.9 && z[2].timeIntervalSince(z[1]) >= 0.9) }
        let s = await RequestLimit.shared.snapshot()
        #expect(s.rejections == 2 && s.givenUp == 0)
    }

    /// After a 429 the next requests to this server go out paced (0.4 s apart) instead of in a burst
    @Test func paceAfterRejection() async throws {
        await RequestLimit.shared.reset()
        let m = try MockLibrary()
        try await m.start()
        defer { m.stop() }
        m.limit(1, retryAfter: "0.3")
        let c = LibraryClient(address: m.address, fingerprint: m.fingerprint)
        _ = try await c.sendMessage("GET", "/server")                  // one 429, then through
        let start = Date()
        async let a = c.sendMessage("GET", "/server")
        async let b = c.sendMessage("GET", "/server")
        async let d = c.sendMessage("GET", "/server")
        _ = try await (a, b, d)
        let z = m.requests.suffix(3).sorted()
        #expect(z.count == 3)
        // Measured against the start, not against each other: the mock stamps on receipt, and a first request delayed
        // under load moved up to the second (GitHub runner: gap below 0.35 s although sent paced). Delay only pushes
        // later; in a burst all three would arrive right after the start
        if z.count == 3 {
            #expect(z[1].timeIntervalSince(start) >= 0.35 && z[2].timeIntervalSince(start) >= 0.75,
                    "Empfang nach \(z.map { ($0.timeIntervalSince(start) * 1000).rounded() }) ms")
        }
        await RequestLimit.shared.reset()
        // no pacing without a 429
        let t0 = Date()
        async let e = c.sendMessage("GET", "/server")
        async let f = c.sendMessage("GET", "/server")
        _ = try await (e, f)
        #expect(Date().timeIntervalSince(t0) < 0.35)
    }

    /// What somebody waits for does not queue behind paced background requests
    @Test func urgentOvertakesThePace() async throws {
        await RequestLimit.shared.reset()
        let m = try MockLibrary()
        try await m.start()
        defer { m.stop() }
        m.limit(1, retryAfter: "0.3")
        let c = LibraryClient(address: m.address, fingerprint: m.fingerprint)
        _ = try await c.sendMessage("GET", "/server")                  // one 429, now paced
        let background = (0..<6).map { _ in Task { _ = try await c.sendMessage("GET", "/server") } }
        try await Task.sleep(for: .milliseconds(50))
        let t0 = Date()
        _ = try await RequestLimit.$urgent.withValue(true) { try await c.sendMessage("GET", "/server") }
        #expect(Date().timeIntervalSince(t0) < 1)                      // the sixth in the queue waits over 2 s
        for b in background { try await b.value }
        await RequestLimit.shared.reset()
    }

    @Test func atMostThreeAttempts() async throws {
        await RequestLimit.shared.reset()
        let m = try MockLibrary()
        try await m.start()
        defer { m.stop() }
        m.limit(100, retryAfter: "0.3")
        let c = LibraryClient(address: m.address, fingerprint: m.fingerprint)
        await #expect(throws: ControlError.self) { _ = try await c.sendMessage("GET", "/server") }
        do { _ = try await c.sendMessage("GET", "/server") } catch let f as ControlError {
            #expect(f.status == 429 && f.code == "too_many_requests")
        }
        #expect(m.requests.count == 6)                           // two calls with three attempts each, no loop
        #expect(await RequestLimit.shared.snapshot().givenUp == 2)
    }

    @Test func doNotWaitOutLongBlock() async throws {
        await RequestLimit.shared.reset()
        let m = try MockLibrary()
        try await m.start()
        defer { m.stop() }
        m.limit(1, retryAfter: "900")                           // like the PIN lock: 15 minutes
        let c = LibraryClient(address: m.address, fingerprint: m.fingerprint)
        let t0 = Date()
        await #expect(throws: ControlError.self) { _ = try await c.sendMessage("GET", "/server") }
        #expect(Date().timeIntervalSince(t0) < 2)
        #expect(m.requests.count == 1)
    }

    @Test func otherRequestsWaitToo() async throws {
        await RequestLimit.shared.reset()
        let m = try MockLibrary()
        try await m.start()
        defer { m.stop() }
        m.limit(1, retryAfter: "1")
        let c = LibraryClient(address: m.address, fingerprint: m.fingerprint)
        // five at once: one hits the limit, the others run before or wait along afterwards
        try await withThrowingTaskGroup(of: Void.self) { g in
            for _ in 0..<5 { g.addTask { _ = try await c.sendMessage("GET", "/server") } }
            try await g.waitForAll()
        }
        #expect(m.requests.count == 6)
    }

    @Test func patternWithoutIDs() async {
        #expect(RequestLimit.pattern("/titles/tit-30") == "/titles/{id}")
        #expect(RequestLimit.pattern("/series/ser-n-hafenamt-lindholm/episodes") == "/series/{id}/episodes")
        #expect(RequestLimit.pattern("/files/dat-29/chapters") == "/files/{id}/chapters")
        #expect(RequestLimit.pattern("/lists/watchlist") == "/lists/watchlist")
        #expect(RequestLimit.pattern("/jobs/enqueue") == "/jobs/enqueue")
        let g = RequestLimit()
        await g.count("GET", "/titles/tit-1")
        await g.count("GET", "/titles/tit-2")
        await g.count("GET", "/lists/watchlist")
        let st = await g.snapshot()
        #expect(st.requests["GET /titles/{id}"] == 2)
        #expect(st.requestsPerMinute["GET /lists/watchlist"] == 1)
        #expect(st.history.count == 3)
    }
}

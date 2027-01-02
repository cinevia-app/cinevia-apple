import Foundation

/// Rate limit of the server (server session 17, docs/server.md "request limit"): more than 20 catalog requests per
/// second and token (peak 60) are answered with `429 too_many_requests` and `Retry-After`. The app waits that long and
/// retries at most twice; after that it gives up the request (error as usual). During the wait all other requests to
/// the same server wait too, instead of hitting the limit again. Never in a loop: every request has at most three
/// attempts, and a waiting time over 30 s (PIN lock 15 min, pairing) is not waited for.
public actor RequestLimit {
    public static let shared = RequestLimit()
    /// Retries after a 429 (so at most three attempts in total)
    public static let maxRetries = 2
    /// Do not wait for longer waiting times (locks after failed attempts last minutes)
    public static let longestWait: Double = 30
    /// Without a readable `Retry-After`
    public static let defaultWait: Double = 1
    /// After a 429, for this long (seconds) paced: requests to this server `paceInterval` apart instead of in a
    /// burst (app launch, looking up several titles; Engine task 11, point 3)
    public static let paceDuration: Double = 10
    public static let paceInterval: Double = 0.4
    /// Somebody waits for this answer (the page just opened): while paced it does not queue behind what the app fetches in the
    /// background. `Retry-After` counts for it as well. Without it a title opened shortly after launch took up to 6 s.
    @TaskLocal public static var urgent = false
    private var pacedUntil: [String: Date] = [:]
    private var nextSlot: [String: Date] = [:]

    private var lockedTo: [String: Date] = [:]
    private var rejections = 0, givenUp = 0, waited = 0.0
    /// Requests per pattern ("GET /series/{id}/episodes") since launch and their times in the last minute
    private var requests: [String: Int] = [:]
    private var recent: [(time: Date, pattern: String)] = []

    public struct Status: Sendable, Codable, Equatable {
        /// 429s since launch, of those given up without another attempt, and how long was waited in total
        public var rejections: Int
        public var givenUp: Int
        public var waitedSeconds: Double
        /// How long requests to this server still wait (seconds), 0 = free
        public var lockedSecondsRemaining: Double
        /// Requests to the server per pattern since launch and in the last 60 s (Engine 10, step 4)
        public var requests: [String: Int] = [:]
        public var requestsPerMinute: [String: Int] = [:]
        /// The last 40 requests ("12:03:04.512 GET /lists/watchlist")
        public var history: [String] = []
    }

    /// Before every request to the server (LibraryClient): count
    public func count(_ method: String, _ path: String) {
        let m = "\(method) \(Self.pattern(path))"
        requests[m, default: 0] += 1
        let now = Date()
        recent.append((now, m))
        if recent.count > 2000 || (recent.first.map { now.timeIntervalSince($0.time) > 60 } ?? false) {
            recent.removeAll { now.timeIntervalSince($0.time) > 60 }
        }
    }

    /// Path without ids: segments like tit-30, ser-n-akte-x, dat-29 and job ids become "{id}"
    public nonisolated static func pattern(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map { t in
            let s = String(t)
            guard let i = s.firstIndex(of: "-") else { return s }
            let length = s.distance(from: s.startIndex, to: i)
            guard (2...4).contains(length), s[s.startIndex..<i].allSatisfy({ $0.isLowercase }) else { return s }
            return "{id}"
        }.joined(separator: "/")
    }

    public func snapshot(server: String? = nil) -> Status {
        let rest = server.flatMap { lockedTo[$0] }.map { max(0, $0.timeIntervalSinceNow) }
            ?? lockedTo.values.map { max(0, $0.timeIntervalSinceNow) }.max() ?? 0
        let now = Date()
        var minute: [String: Int] = [:]
        for j in recent where now.timeIntervalSince(j.time) <= 60 { minute[j.pattern, default: 0] += 1 }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        let history = recent.suffix(40).map { "\(f.string(from: $0.time)) \($0.pattern)" }
        return Status(rejections: rejections, givenUp: givenUp, waitedSeconds: (waited * 10).rounded() / 10,
                     lockedSecondsRemaining: (rest * 10).rounded() / 10, requests: requests, requestsPerMinute: minute,
                     history: Array(history))
    }

    public func reset() {
        lockedTo = [:]
        pacedUntil = [:]; nextSlot = [:]
        rejections = 0; givenUp = 0; waited = 0
        requests = [:]; recent = []
    }

    /// `Retry-After` as seconds (also with decimals) or HTTP date; missing or unreadable: 1 s; never negative.
    public nonisolated static func waitSeconds(_ value: String?, now: Date = Date()) -> Double {
        guard let w = value?.trimmingCharacters(in: .whitespaces), !w.isEmpty else { return defaultWait }
        if let s = Double(w.replacingOccurrences(of: ",", with: ".")), s.isFinite { return max(0, s) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let d = f.date(from: w) { return max(0, d.timeIntervalSince(now)) }
        return defaultWait
    }

    /// Before every request: if a waiting time runs for this server, sleep until it ends.
    public func waitUntilFree(_ server: String) async {
        if let to = lockedTo[server] {
            let rest = to.timeIntervalSinceNow
            if rest > 0 {
                waited += rest
                try? await Task.sleep(for: .milliseconds(Int(rest * 1000)))
            } else {
                lockedTo[server] = nil
            }
        }
        // Paced after a 429: every request gets its slot (the actor assigns it before sleeping)
        guard let t = pacedUntil[server], t > Date() else { pacedUntil[server] = nil; return }
        if Self.urgent { return }
        let now = Date()
        let slot = max(now, nextSlot[server] ?? now)
        nextSlot[server] = slot.addingTimeInterval(Self.paceInterval)
        let waitFor = slot.timeIntervalSince(now)
        if waitFor > 0 {
            waited += waitFor
            try? await Task.sleep(for: .milliseconds(Int(waitFor * 1000)))
        }
    }

    /// After a 429: whether another attempt is worth it (`attempt` counts from 0). Sets the waiting time for all requests.
    public func refused(_ server: String, retryAfter: String?, attempt: Int) -> Bool {
        rejections += 1
        let s = Self.waitSeconds(retryAfter)
        guard attempt < Self.maxRetries, s <= Self.longestWait else {
            givenUp += 1
            return false
        }
        // At least a quarter second, otherwise the next attempt would hit the same full bucket
        let to = Date().addingTimeInterval(max(s, 0.25))
        if to > lockedTo[server] ?? .distantPast { lockedTo[server] = to }
        pacedUntil[server] = to.addingTimeInterval(Self.paceDuration)
        if (nextSlot[server] ?? .distantPast) < to { nextSlot[server] = to }
        return true
    }

    /// Runs `request` and retries it after a 429 as described above. `request` returns data and response;
    /// the last response (also a 429) comes back, network errors pass through unchanged.
    public static func run(server: String, _ request: @Sendable () async throws -> (Data, HTTPURLResponse?))
        async throws -> (Data, HTTPURLResponse?) {
        var attempt = 0
        while true {
            await shared.waitUntilFree(server)
            let (d, a) = try await request()
            guard a?.statusCode == 429 else { return (d, a) }
            guard await shared.refused(server, retryAfter: a?.value(forHTTPHeaderField: "Retry-After"), attempt: attempt) else {
                return (d, a)
            }
            attempt += 1
        }
    }
}

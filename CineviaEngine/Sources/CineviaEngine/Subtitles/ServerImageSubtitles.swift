import CoreGraphics
import Foundation
import ImageIO

/// Schedule of a bitmap subtitle from the server (`GET /files/{id}/subtitles/{track}?format=images`, protocol
/// `SubtitleImages`, extension `subtitle_images`). Times in seconds from the start of the file or playlist,
/// position and size in the `resolution` space (video area).
public struct ServerBitmapSchedule: Decodable, Sendable, Equatable {
    public struct ImageSize: Decodable, Sendable, Equatable {
        public var width: Int
        public var height: Int
    }

    public struct Entry: Decodable, Sendable, Equatable {
        public var number: Int
        public var start: Double
        public var end: Double
        /// Path to the PNG, usually absolute from the server root (`/api/v2/files/…/images/3`)
        public var image: String
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
        public var forced: Bool?
    }

    public var track: Int
    public var resolution: ImageSize
    public var items: [Entry]
}

/// The server is still reading an image's bitmap track (DVD, Blu-ray, M2TS) for the first time: `503 subtitle_being_read`
/// with `percent` and `Retry-After` (5 s, 30 s if others are waiting). The track stays selected; the app asks again after the
/// given time.
public struct ServerSubtitleBeingRead: Error, Sendable, Equatable {
    public var percent: Int?
    /// Runs ahead of this one at the server
    public var before: Int?
    public var retryAfter: Double

    public init(percent: Int?, before: Int?, retryAfter: Double) {
        self.percent = percent; self.before = before; self.retryAfter = retryAfter
    }

    /// From a 503 response (problem+JSON with `code` and `detail_values`); nil if it is a different error
    public static func off(status: Int, header: [AnyHashable: Any], data: Data) -> ServerSubtitleBeingRead? {
        guard status == 503, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              j["code"] as? String == "subtitle_being_read" || j["detail_code"] as? String == "subtitle_being_read" else { return nil }
        let w = j["detail_values"] as? [String: Any]
        let retry = header.first { ($0.key as? String)?.lowercased() == "retry-after" }.flatMap { Double("\($0.value)") }
        // At least 2 s, at most 60 s (the server names 5 or 30)
        return ServerSubtitleBeingRead(percent: (w?["percent"] as? NSNumber)?.intValue, before: (w?["before"] as? NSNumber)?.intValue,
                                           retryAfter: min(60, max(2, retry ?? 5)))
    }
}

/// A bitmap subtitle track whose images the server delivers as PNG. The engine asks per tick for the image at the time
/// and has the next ones preloaded. Easy on the Pi: the schedule only when the track is selected, at most two
/// image requests at the same time, only the next `leadIn` images, cache at most `limit` images; an image
/// that fails twice is not fetched again.
public final class ServerBitmapSubtitleTrack: @unchecked Sendable {
    /// Loads an address (schedule or PNG); throws on error or a status other than 200
    public typealias Fetcher = @Sendable (URL) async throws -> Data

    public struct Stats: Sendable, Codable, Equatable {
        /// "waiting", "loading", "ready", "being read …", "error: …"
        public var schedule = "waiting"
        public var items = 0
        public var forcedCount = 0
        public var imagesLoaded = 0
        public var bytes = 0
        public var failure = 0
        public var inFlightCount = 0
        public var maxInFlight = 0
        public var cacheCount = 0
        /// Image was due at the time but not there yet (preloaded too late)
        public var missed = 0
        /// Server is still reading the track (503 subtitle_being_read): progress and how often the app asked again
        public var beingReadPercent: Int?
        public var beingReadRequests = 0
    }

    public static let concurrent = 2
    public static let leadIn = 4
    public static let limit = 12

    public let scheduleURL: URL
    private let fetch: Fetcher
    private let lock = NSLock()
    private var plan: ServerBitmapSchedule?
    private var planLoadTask: Task<Void, Never>?
    private var images: [Int: CGImage] = [:]
    /// Order of use (most recently needed at the back)
    private var usage: [Int] = []
    private var running: Set<Int> = []
    private var attempts: [Int: Int] = [:]
    private var stat = Stats()
    private var lastDue: Int?
    /// After loading an image or the schedule (the engine then redraws, also when paused)
    public var loaded: (@Sendable () -> Void)?

    public init(schedule: URL, fetch: @escaping Fetcher) {
        scheduleURL = schedule
        self.fetch = fetch
    }

    /// With header fields (token) and its own URLSession (pinned key), like the engine's range reader
    public convenience init(schedule: URL, header: [String: String], session: URLSession?) {
        let s = session ?? .shared
        self.init(schedule: schedule) { url in
            try await Self.fetch(url, header: header, session: s)
        }
    }

    /// Fetch an address of the server with 200 (schedule, PNG, subtitle file). `503 subtitle_being_read` arrives as
    /// `ServerSubtitleBeingRead`; `503 file_moving` waits out the server's time and asks again
    /// (`FileMotion`), a `404` after that is final.
    static func fetch(_ url: URL, header: [String: String], session s: URLSession) async throws -> Data {
        try await FileMotion.shared.waitFor(method: FileMotion.method(url), file: FileMotion.fileID(url), givenUp: { _ in
            URLError(.badServerResponse, userInfo: ["status": 503])
        }) {
            var r = URLRequest(url: url, timeoutInterval: 20)
            for (k, v) in header { r.setValue(v, forHTTPHeaderField: k) }
            let (data, response) = try await s.data(for: r)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if let w = ServerSubtitleBeingRead.off(status: status, header: http?.allHeaderFields ?? [:], data: data) { throw w }
            if let b = FileInMotion.off(status: status, header: http?.allHeaderFields ?? [:], data: data) { throw b }
            guard status == 200 else { throw URLError(.badServerResponse, userInfo: ["status": status]) }
            return data
        }
    }

    public var statsSnapshot: Stats {
        lock.withLock {
            var s = stat
            s.inFlightCount = running.count
            s.cacheCount = images.count
            return s
        }
    }

    public var schedule: ServerBitmapSchedule? { lock.withLock { plan } }

    /// Load the schedule (once; after an error, again on the next call)
    public func start() {
        let go: Bool = lock.withLock {
            guard plan == nil, planLoadTask == nil else { return false }
            stat.schedule = "loading"
            return true
        }
        guard go else { return }
        let t = Task { [weak self] in
            // 503 subtitle_being_read: ask again after Retry-After as long as the track exists (task cancelled
            // or track gone: end). While waiting, the loop does not hold on to the track.
            while !Task.isCancelled {
                guard let waitFor = await self?.scheduleAttempt() else { return }
                try? await Task.sleep(for: .seconds(waitFor))
            }
        }
        lock.withLock { if plan == nil, !stat.schedule.hasPrefix("error") { planLoadTask = t } }
    }

    /// One attempt to fetch the schedule; returns seconds until the next attempt (nil: done or error)
    private func scheduleAttempt() async -> Double? {
        do {
            let data = try await fetch(scheduleURL)
            var p = try JSONDecoder().decode(ServerBitmapSchedule.self, from: data)
            p.items.sort { $0.start < $1.start }
            lock.withLock {
                plan = p
                stat.schedule = "ready"
                stat.beingReadPercent = nil
                stat.items = p.items.count
                stat.forcedCount = p.items.filter { $0.forced == true }.count
                planLoadTask = nil
            }
        } catch let w as ServerSubtitleBeingRead {
            lock.withLock {
                stat.schedule = "being read" + (w.percent.map { " \($0) %" } ?? "")
                stat.beingReadPercent = w.percent
                stat.beingReadRequests += 1
            }
            loaded?()
            return w.retryAfter
        } catch {
            lock.withLock {
                stat.schedule = "error: \(Self.short(error))"
                stat.beingReadPercent = nil
                planLoadTask = nil
            }
        }
        loaded?()
        return nil
    }

    /// Is the schedule waiting for the server (503 subtitle_being_read)? Then the progress in percent (or -1)
    public var beingRead: Int? {
        lock.withLock { stat.schedule.hasPrefix("being read") ? (stat.beingReadPercent ?? -1) : nil }
    }

    /// Stop loading (track deselected)
    public func stop() {
        // Cancel outside the lock: cancellation handlers run synchronously (docs/engine-concurrency.md)
        let t = lock.withLock { () -> Task<Void, Never>? in defer { planLoadTask = nil }; return planLoadTask }
        t?.cancel()
    }

    /// Index of the entry visible at time `t` (the last one with start <= t < ende)
    static func index(_ e: [ServerBitmapSchedule.Entry], at t: Double, onlyForced: Bool) -> Int? {
        // Binary search: first entry with start > t
        var lo = 0, hi = e.count
        while lo < hi {
            let m = (lo + hi) / 2
            if e[m].start <= t { lo = m + 1 } else { hi = m }
        }
        var i = lo - 1
        // Overlaps are rare; going back a few is enough
        var steps = 0
        while i >= 0, steps < 8 {
            if e[i].end > t, !onlyForced || e[i].forced == true { return i }
            i -= 1
            steps += 1
        }
        return nil
    }

    /// The image at time `t` (seconds on the engine's timeline, offset already subtracted); nil if none
    /// is visible or it is not loaded yet.
    public func image(at t: Double, onlyForced: Bool = false) -> SubtitleImage? {
        lock.withLock {
            guard let p = plan, let i = Self.index(p.items, at: t, onlyForced: onlyForced) else {
                lastDue = nil
                return nil
            }
            let e = p.items[i]
            guard let img = images[e.number] else {
                if lastDue != e.number { lastDue = e.number; stat.missed += 1 }
                return nil
            }
            lastDue = e.number
            if let k = usage.firstIndex(of: e.number) { usage.remove(at: k) }
            usage.append(e.number)
            return SubtitleImage(image: img, frame: CGRect(x: e.x, y: e.y, width: e.width, height: e.height),
                                 canvas: CGSize(width: max(p.resolution.width, 1), height: max(p.resolution.height, 1)),
                                 time: Nanoseconds.from(seconds: e.start))
        }
    }

    /// Fetch the visible image and the next `leadIn` images from `t`, at most `concurrent` requests in flight.
    public func preload(fromPoint t: Double, onlyForced: Bool = false) {
        let jobs: [(Int, URL)] = lock.withLock {
            guard let p = plan, !p.items.isEmpty else { return [] }
            // from the visible one, otherwise from the next one
            var i = Self.index(p.items, at: t, onlyForced: onlyForced)
                ?? p.items.firstIndex { $0.start > t } ?? p.items.count
            var wanted: [ServerBitmapSchedule.Entry] = []
            while i < p.items.count, wanted.count < Self.leadIn {
                let e = p.items[i]
                if !onlyForced || e.forced == true { wanted.append(e) }
                i += 1
            }
            var new: [(Int, URL)] = []
            for e in wanted where images[e.number] == nil && !running.contains(e.number) && attempts[e.number, default: 0] < 2 {
                guard running.count < Self.concurrent else { break }
                guard let url = URL(string: e.image, relativeTo: scheduleURL)?.absoluteURL else { continue }
                running.insert(e.number)
                attempts[e.number, default: 0] += 1
                stat.maxInFlight = max(stat.maxInFlight, running.count)
                new.append((e.number, url))
            }
            // Make room: first images that are not wanted, those not needed for the longest time
            let keep = Set(wanted.map(\.number))
            while images.count + new.count > Self.limit,
                  let old = usage.first(where: { !keep.contains($0) }) ?? images.keys.first(where: { !keep.contains($0) }) {
                images[old] = nil
                usage.removeAll { $0 == old }
            }
            return new
        }
        for (number, url) in jobs {
            Task { [weak self] in
                guard let self else { return }
                var img: CGImage?
                var size = 0
                do {
                    let data = try await fetch(url)
                    size = data.count
                    img = Self.png(data)
                } catch {}
                lock.withLock {
                    running.remove(number)
                    if let img {
                        images[number] = img
                        usage.append(number)
                        stat.imagesLoaded += 1
                        stat.bytes += size
                    } else {
                        stat.failure += 1
                    }
                }
                loaded?()
            }
        }
    }

    static func png(_ data: Data) -> CGImage? {
        guard let q = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(q, 0, nil)
    }

    static func short(_ e: any Error) -> String {
        if let u = e as? URLError, let s = u.userInfo["status"] as? Int { return "HTTP \(s)" }
        if e is ServerSubtitleBeingRead { return "HTTP 503" }
        if e is DecodingError { return "schedule unreadable" }
        return (e as NSError).localizedDescription
    }
}

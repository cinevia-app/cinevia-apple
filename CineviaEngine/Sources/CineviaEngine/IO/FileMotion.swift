import Foundation

/// The server no longer finds the file at its path, and the scan after a change in the folder is still pending:
/// `503 file_moving` with `Retry-After` (seconds) and `detail_values.seconds` (task Engine 26, item 2; server
/// from 1f8de26, openapi `SourceUnreachable`). Maybe it was only moved or renamed: after the given
/// time the same id delivers again from the new path, or a `404` comes (final).
public struct FileInMotion: Error, Sendable, Equatable, CustomStringConvertible {
    public static let code = "file_moving"
    public static let codes: Set<String> = [code]

    /// Seconds until the next attempt (`Retry-After`, otherwise `detail_values.seconds`), clamped to 1 … 120
    public var retryAfter: Double
    /// `detail_values.file_id`, if the server names it
    public var fileID: String?

    public init(retryAfter: Double, fileID: String? = nil) {
        self.retryAfter = retryAfter
        self.fileID = fileID
    }

    public var description: String { "HTTP 503 (\(Self.code)), new attempt in \(Int(retryAfter.rounded())) s" }

    /// Without a value from the server: 10 s (that is what it names during a scan)
    public static let unspecified = 10.0
    /// Limits of a wait: never faster than 1 s (no loop), never longer than 2 min at a stretch (the server names
    /// the watcher's remaining quiet time + 2 s, about 62 s)
    public static let limits: ClosedRange<Double> = 1...120

    /// From a 503 response (problem+JSON with `code` or `detail_code`); nil if it is a different error
    public static func off(status: Int, header: [AnyHashable: Any], data: Data) -> FileInMotion? {
        guard status == 503, !data.isEmpty, data.count < 65536,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              codes.contains(j["detail_code"] as? String ?? "") || codes.contains(j["code"] as? String ?? "") else { return nil }
        let w = j["detail_values"] as? [String: Any]
        let retry = header.first { ($0.key as? String)?.lowercased() == "retry-after" }
            .flatMap { Double("\($0.value)".trimmingCharacters(in: .whitespaces)) }
        let sec = retry ?? (w?["seconds"] as? NSNumber)?.doubleValue ?? unspecified
        return FileInMotion(retryAfter: min(limits.upperBound, max(limits.lowerBound, sec)),
                               fileID: w?["file_id"] as? String)
    }
}

/// Waiting for a file in motion: whoever reads from the server (stream and disc content via `HTTPByteSource`, subtitles,
/// in the app chapters and subtitle list) waits out the given time on `503 file_moving` and asks the same
/// again, in total at most `deadline` from the first 503. The feeder waits meanwhile, the engine buffers and then
/// continues playing at the same position (the same range). A `404` after waiting is final (`Verdict.method`).
///
/// The state is shared (at most one playback runs): for the hint "File is being moved", diagnostics and
/// the app's `get_connection`.
public final class FileMotion: @unchecked Sendable {
    public static let shared = FileMotion()

    public enum Verdict: String, Sendable {
        /// The same id delivers again
        case next
        /// `404` after waiting: the file is gone
        case method
        /// Still 503 after `deadline`, or a different error
        case givenUp
    }

    public struct Status: Sendable, Equatable {
        /// At least one reader is currently waiting
        public var waiting = false
        /// File of the current or last motion (`dat-…`), as far as known
        public var file: String?
        /// Start of the current or last motion
        public var since: Date?
        /// When the next attempt is due (the earliest of all waiters)
        public var nextAttempt: Date?
        /// 503 responses in the current or last motion
        public var responses = 0
        /// Motions since launch per outcome
        public var next = 0
        public var method = 0
        public var givenUp = 0
        public var lastExit: Verdict?
        public var lastEnd: Date?
        /// Duration of the last finished motion in seconds
        public var lastDuration: Double?
        /// Who waited (stream, content, subtitles, chapters …): number of 503s per route since launch
        public var paths: [String: Int] = [:]

        public init() {}
    }

    private let lock = NSLock()
    private var snapshot = Status()
    private var waiting = 0
    private var worst: Verdict?
    private var _deadline: TimeInterval = 300
    private var observer: [UUID: @Sendable (Status) -> Void] = [:]

    public init() {}

    /// Total deadline from a reader's first 503 (seconds). 5 minutes: the server names about 62 s (the watcher's
    /// quiet time) and then 10 s per attempt while the scan runs; scanning a large folder on the Pi
    /// takes minutes. Tests set it shorter.
    public var deadline: TimeInterval {
        get { lock.withLock { _deadline } }
        set { lock.withLock { _deadline = newValue } }
    }

    /// For tests and `-bewegung-factor`: shorten wait times (1 = as the server names them)
    public var factor: Double {
        get { lock.withLock { _factor } }
        set { lock.withLock { _factor = newValue > 0 ? newValue : 1 } }
    }
    private var _factor = 1.0

    public var current: Status { lock.withLock { snapshot } }

    /// Reports every change of the state (start, each 503, end); the call comes from arbitrary threads
    @discardableResult
    public func observe(_ f: @escaping @Sendable (Status) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observer[id] = f }
        return id
    }

    public func forget(_ id: UUID) { lock.withLock { observer[id] = nil } }

    /// For tests
    public func reset() {
        lock.withLock { snapshot = Status(); waiting = 0; worst = nil }
    }

    /// A reader's waiting: starts with its first 503, ends with `end`
    public final class Run: @unchecked Sendable {
        let fileMotion: FileMotion
        let method: String
        let beginning = Date()
        private var finished = false
        private let lock = NSLock()

        init(_ b: FileMotion, method: String) { fileMotion = b; self.method = method }

        /// A (further) 503: seconds until the next attempt; nil if the deadline is over (then give up)
        public func next(_ b: FileInMotion, file: String?) -> Double? {
            let rest = fileMotion.deadline - Date().timeIntervalSince(beginning)
            guard rest > 0 else { return nil }
            let waitFor = min(b.retryAfter * fileMotion.factor, rest)
            fileMotion.response(method: method, file: b.fileID ?? file, waitFor: waitFor)
            return waitFor
        }

        public func end(_ a: Verdict?) {
            let isFirstTime: Bool = lock.withLock { defer { finished = true }; return !finished }
            if isFirstTime { fileMotion.end(a) }
        }
    }

    /// A reader starts waiting (its first 503)
    public func begin(method: String) -> Run {
        lock.withLock {
            if waiting == 0 {
                snapshot.waiting = true
                snapshot.since = Date()
                snapshot.responses = 0
                snapshot.file = nil
                worst = nil
            }
            waiting += 1
        }
        return Run(self, method: method)
    }

    private func response(method: String, file: String?, waitFor: Double) {
        let (s, b): (Status, [@Sendable (Status) -> Void]) = lock.withLock {
            snapshot.responses += 1
            snapshot.paths[method, default: 0] += 1
            if let file { snapshot.file = file }
            let scheduled_at = Date().addingTimeInterval(waitFor)
            if snapshot.nextAttempt.map({ $0 < Date() || scheduled_at < $0 }) ?? true { snapshot.nextAttempt = scheduled_at }
            return (snapshot, Array(observer.values))
        }
        print("[Engine] " + "MOTION \(method) \(s.file ?? "?"): file is being moved, attempt in \(String(format: "%.0f", waitFor)) s")
        for f in b { f(s) }
    }

    /// End of a run; nil: cancelled (playback closed, track deselected), does not count
    private func end(_ a: Verdict?) {
        let done: (Status, [@Sendable (Status) -> Void])? = lock.withLock {
            waiting = max(0, waiting - 1)
            if let a {
                // The worst outcome of all readers applies: weg before aufgegeben before weiter
                let rank: [Verdict: Int] = [.next: 0, .givenUp: 1, .method: 2]
                if worst.map({ rank[a]! > rank[$0]! }) ?? true { worst = a }
            }
            // Gone for one reader is gone for all: playback stops now and asks at once, while blocks fetched in advance for
            // likely jumps may still be waiting for their next attempt
            if a == .method { (snapshot.lastExit, snapshot.lastEnd) = (.method, Date()) }
            guard waiting == 0, snapshot.waiting else { return nil }
            snapshot.waiting = false
            snapshot.nextAttempt = nil
            snapshot.lastEnd = Date()
            snapshot.lastDuration = snapshot.since.map { Date().timeIntervalSince($0) }
            snapshot.lastExit = worst
            switch worst {
            case .next: snapshot.next += 1
            case .method: snapshot.method += 1
            case .givenUp: snapshot.givenUp += 1
            case nil: break
            }
            return (snapshot, Array(observer.values))
        }
        guard let (s, b) = done else { return }
        print("[Engine] " + "MOTION \(s.file ?? "?") end after \(String(format: "%.1f", s.lastDuration ?? 0)) s: \(s.lastExit?.rawValue ?? "canceled")")
        for f in b { f(s) }
    }

    /// Runs `work`; if it throws `FileInMotion`, waits the given time and tries again, up to the deadline.
    /// After that the error `givenUp` arrives. Any other error after a wait ends the motion: `404`/`410`
    /// as `method` (`notFound`), otherwise as `givenUp`.
    public func waitFor<T>(method: String, file: String? = nil, notFound: (Error) -> Bool = FileMotion.notFound,
                         givenUp: (FileInMotion) -> Error = { $0 },
                         _ work: () async throws -> T) async throws -> T {
        var run: Run?
        while true {
            do {
                let r = try await work()
                run?.end(.next)
                return r
            } catch let b as FileInMotion {
                if run == nil { run = begin(method: method) }
                guard let waitFor = run!.next(b, file: file) else {
                    run!.end(.givenUp)
                    throw givenUp(b)
                }
                do {
                    try await Task.sleep(for: .seconds(waitFor))
                } catch {
                    run!.end(nil)
                    throw error
                }
            } catch {
                if let run {
                    let isCancellation = error is CancellationError || (error as? URLError)?.code == .cancelled
                    run.end(isCancellation ? nil : notFound(error) ? .method : .givenUp)
                }
                throw error
            }
        }
    }

    /// `404`/`410` from `HTTPByteSource` and the subtitle fetchers (`URLError` with `status`)
    public static func notFound(_ failure: Error) -> Bool {
        if case let ByteSourceError.http(status, _, _) = failure { return status == 404 || status == 410 }
        if let u = failure as? URLError, let s = u.userInfo["status"] as? Int { return s == 404 || s == 410 }
        return false
    }

    /// `dat-…` from `/api/v2/files/<id>/…`
    public static func fileID(_ url: URL) -> String? {
        let t = url.pathComponents
        guard let i = t.firstIndex(of: "files"), i + 1 < t.count else { return nil }
        return t[i + 1]
    }

    /// Route from the address: stream, content, subtitles, chapters
    public static func method(_ url: URL) -> String {
        let t = url.pathComponents
        guard let i = t.firstIndex(of: "files"), i + 2 < t.count else { return "file" }
        return t[i + 2]
    }
}

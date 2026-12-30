import Foundation

/// Reconnecting playback when the server is gone (task Engine 12, item 1): `HTTPByteSource` re-requests a
/// range whose connection failed (refused, timeout, dropped, 502/503/504) after 1, 2, 4, 8,
/// 16 s, in total at most `deadline` (60 s) from the first error. The feeder waits meanwhile; the engine
/// buffers and then continues playing at the same position (the same range). Only after the deadline does the error
/// reach the engine (`failed`); the app then offers "Try again".
///
/// Time in the background does not count (`setAway`): the system suspends the app and closes its connections there, so
/// that after a minute away the deadline was over at the first error after returning, without a single real attempt.
///
/// The state is shared (at most one playback runs), for diagnostics and the app's `get_connection`.
public final class NetworkReconnect: @unchecked Sendable {
    public static let shared = NetworkReconnect()

    public struct Status: Sendable, Equatable {
        /// Currently reconnecting
        public var isConnecting: Bool
        /// Attempts in the current or last interruption
        public var attempts: Int
        /// Interruptions after which playback continued, and those given up after the deadline (since launch)
        public var reconnected: Int
        public var givenUp: Int
        public var lastError: String?
        /// Start of the current or last interruption
        public var since: Date?
        /// Duration of the last finished interruption in seconds
        public var lastDuration: Double?
    }

    private let lock = NSLock()
    private var snapshot = Status(isConnecting: false, attempts: 0, reconnected: 0, givenUp: 0)
    private var _deadline: TimeInterval = 60
    /// Background: since when, and all earlier times together (seconds of `uptime`)
    private var awaySince: Double?
    private var awayTotal = 0.0
    private let uptime: @Sendable () -> Double
    private var _distances: [TimeInterval] = [1, 2, 4, 8, 16]

    public convenience init() { self.init(uptime: { ProcessInfo.processInfo.systemUptime }) }
    /// For tests: own clock
    init(uptime: @escaping @Sendable () -> Double) { self.uptime = uptime }

    /// The app goes to the background (true) or is back (false)
    public func setAway(_ away: Bool) {
        lock.withLock {
            if away {
                if awaySince == nil { awaySince = uptime() }
            } else if let s = awaySince {
                awayTotal += uptime() - s
                awaySince = nil
            }
        }
    }

    /// Seconds that count toward the deadline: stands still in the background
    var activeTime: Double {
        lock.withLock {
            let now = uptime()
            return now - awayTotal - (awaySince.map { now - $0 } ?? 0)
        }
    }

    /// Total deadline from the first error (seconds); tests set it shorter
    public var deadline: TimeInterval {
        get { lock.withLock { _deadline } }
        set { lock.withLock { _deadline = newValue } }
    }

    /// Intervals between the attempts; the last one applies to all further ones
    public var distances: [TimeInterval] {
        get { lock.withLock { _distances } }
        set { lock.withLock { _distances = newValue.isEmpty ? [1] : newValue } }
    }

    /// Time limit of a request while reconnecting: a silent host should not use up the deadline with a single
    /// attempt
    public var requestDeadline: TimeInterval { 10 }

    public var current: Status { lock.withLock { snapshot } }

    func distance(_ attempt: Int) -> TimeInterval {
        let a = distances
        return a[min(attempt, a.count - 1)]
    }

    func attempt(_ url: URL, _ failure: Error, number: Int, waitFor: TimeInterval) {
        let text = Self.text(failure)
        lock.withLock {
            if !snapshot.isConnecting { snapshot.isConnecting = true; snapshot.since = Date(); snapshot.attempts = 0 }
            snapshot.attempts += 1
            snapshot.lastError = text
        }
        print("[Engine] " + "NET \(url.lastPathComponent): \(text), attempt \(number) in \(String(format: "%.0f", waitFor)) s")
    }

    func reconnected(_ url: URL) {
        let duration: Double? = lock.withLock {
            guard snapshot.isConnecting else { return nil }
            snapshot.isConnecting = false
            snapshot.reconnected += 1
            let d = snapshot.since.map { Date().timeIntervalSince($0) }
            snapshot.lastDuration = d
            return d
        }
        if let duration { print("[Engine] " + "NET reconnected after \(String(format: "%.1f", duration)) s") }
    }

    func givenUp(_ url: URL, _ failure: Error) {
        lock.withLock {
            guard snapshot.isConnecting else { return }
            snapshot.isConnecting = false
            snapshot.givenUp += 1
            snapshot.lastDuration = snapshot.since.map { Date().timeIntervalSince($0) }
        }
        print("[Engine] " + "NET given up after \(String(format: "%.0f", deadline)) s: \(Self.text(failure))")
    }

    /// For tests
    public func reset() {
        lock.withLock { snapshot = Status(isConnecting: false, attempts: 0, reconnected: 0, givenUp: 0) }
    }

    /// Worth another attempt? Connection errors (except cancellation) and 502/503/504; not 404 (`file_missing`), 401, 403
    public static func temporary(_ failure: Error) -> Bool {
        if failure is CancellationError { return false }
        if let u = failure as? URLError {
            switch u.code {
            case .cancelled, .badURL, .unsupportedURL, .userAuthenticationRequired, .userCancelledAuthentication,
                 .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired:
                return false
            default:
                return true
            }
        }
        if case let ByteSourceError.http(status, _, _) = failure { return [502, 503, 504].contains(status) }
        return false
    }

    public static func text(_ failure: Error) -> String {
        if let u = failure as? URLError { return "URLError \(u.code.rawValue)" }
        return "\(failure)"
    }
}

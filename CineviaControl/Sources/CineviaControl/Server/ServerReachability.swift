import Foundation

/// Reachability of the servers as the `LibraryClient` experiences it (Engine task 12, point 1: server gone and back
/// again). Every request reports whether an answer came (also 4xx/5xx: the server is alive) or the connection failed
/// (refused, timeout, dropped). If it fails, the server counts as disconnected until a probe
/// (`LibraryClient.check`) gets through again. Until then ordinary requests to it are rejected immediately without
/// asking the network: so there are no request loops during an outage, only the probes at 2, 4, 8 … 60 s (the app's
/// watchdog schedules them).
///
/// Cancellations (`URLError.cancelled`, `CancellationError`, e.g. a view that was left) do not count.
public final class ServerReachability: @unchecked Sendable {
    public static let shared = ServerReachability()

    public struct Status: Sendable, Equatable {
        public var separated: Bool
        /// Last connection error (text of the system)
        public var failure: String?
        /// Since when disconnected, or when an answer last came
        public var since: Date
        /// Requests rejected without network since the disconnect
        public var refused: Int
    }

    private let lock = NSLock()
    private var statuses: [String: Status] = [:]
    private var observer: [UUID: @Sendable (String, Status) -> Void] = [:]

    public init() {}

    /// State of a server (address without trailing slash); nil = nothing experienced yet
    public func snapshot(_ address: String) -> Status? {
        lock.withLock { statuses[Self.key(address)] }
    }

    public func isDisconnected(_ address: String) -> Bool {
        snapshot(address)?.separated == true
    }

    /// Observer for changes disconnected/connected (only changes, not every request); returns a token to unsubscribe
    @discardableResult
    public func observe(_ f: @escaping @Sendable (String, Status) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observer[id] = f }
        return id
    }

    public func unregister(_ id: UUID) {
        lock.withLock { _ = observer.removeValue(forKey: id) }
    }

    /// An answer came (whatever the status)
    public func response(_ address: String) {
        report(address, separated: false, failure: nil)
    }

    /// The connection failed
    public func connectionFailed(_ address: String, _ failure: Error) {
        guard Self.counts(failure) else { return }
        report(address, separated: true, failure: Self.text(failure, address: address))
    }

    /// Report the state to the observers once more (an observer did not know the server yet when it changed)
    public func reportAgain(_ address: String) {
        let k = Self.key(address)
        let (s, list) = lock.withLock { (statuses[k], Array(observer.values)) }
        guard let s else { return }
        for f in list { f(k, s) }
    }

    /// A request was rejected without network (counts for the diagnostics)
    func refused(_ address: String) {
        lock.withLock { statuses[Self.key(address)]?.refused += 1 }
    }

    /// For tests and when disconnecting from the server: forget the state
    public func forget(_ address: String) {
        lock.withLock { _ = statuses.removeValue(forKey: Self.key(address)) }
    }

    private func report(_ address: String, separated: Bool, failure: String?) {
        let k = Self.key(address)
        let (change, new, list): (Bool, Status, [@Sendable (String, Status) -> Void]) = lock.withLock {
            let old = statuses[k]
            var s = old ?? Status(separated: separated, failure: failure, since: Date(), refused: 0)
            let change = (old?.separated ?? false) != separated
            if change { s.since = Date(); s.refused = 0 }
            s.separated = separated
            if separated { s.failure = failure } else if !change, old != nil { s.since = Date() }
            statuses[k] = s
            return (change, s, Array(observer.values))
        }
        if change { for f in list { f(k, new) } }
    }

    /// Connection errors that count the server as gone: everything except cancellation
    public static func counts(_ failure: Error) -> Bool {
        if failure is CancellationError { return false }
        if let u = failure as? URLError, u.code == .cancelled { return false }
        return true
    }

    /// Start of the text when the local network is blocked (`localNetworkBlocked`); the app recognizes the case by it
    public static let localNetworkText = "local network blocked"

    /// Short text: "Connection refused (-1004)"; with `address` it recognizes the blocked local network
    public static func text(_ failure: Error, address: String? = nil) -> String {
        guard let u = failure as? URLError else { return "\(failure)" }
        if let address, localNetworkBlocked(u, address: address) {
            return "\(localNetworkText) or no network (\(u.code.rawValue))"
        }
        let name: String = switch u.code {
        case .cannotConnectToHost: "Connection refused"
        case .timedOut: "Timed out"
        case .networkConnectionLost: "Connection lost"
        case .notConnectedToInternet: "no network"
        case .cannotFindHost, .dnsLookupFailed: "Host unknown"
        case .secureConnectionFailed: "TLS failed"
        default: u.localizedDescription
        }
        return "\(name) (\(u.code.rawValue))"
    }

    /// Finding iPad 7: freshly installed, the app reported "no connection to the internet" for a server on the home
    /// network. That is how iOS (and macOS from 15) reports a missing permission for the local network:
    /// `notConnectedToInternet` (-1009), although Wi-Fi is there. Without any network the same code comes; the text
    /// therefore names both. Local means: private IPv4 addresses (10/8, 172.16/12, 192.168/16, 169.254/16), IPv6 fe80::/10 and fc00::/7, names on .local.
    public static func localNetworkBlocked(_ u: URLError, address: String) -> Bool {
        guard u.code == .notConnectedToInternet, let host = URLComponents(string: address)?.host?.lowercased() else { return false }
        return isLocal(host)
    }

    static func isLocal(_ host: String) -> Bool {
        if host.hasSuffix(".local") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            switch (parts[0], parts[1]) {
            case (10, _), (192, 168), (169, 254): return true
            case (172, let b): return (16...31).contains(b)
            default: return false
            }
        }
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return h.hasPrefix("fe8") || h.hasPrefix("fe9") || h.hasPrefix("fea") || h.hasPrefix("feb")
            || h.hasPrefix("fc") || h.hasPrefix("fd")
    }

    static func key(_ address: String) -> String {
        address.hasSuffix("/") ? String(address.dropLast()) : address
    }
}

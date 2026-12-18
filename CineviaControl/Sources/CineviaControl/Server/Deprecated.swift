import Foundation

/// `Deprecation` header of the server (RFC 9745, protocol 1.0.0-rc.1, konformitaet.md G2a): with it the server reports
/// that a request used an old name (e.g. `conversions_per_day` instead of `conversion_per_day`). The app counts it
/// per method and path; the diagnostics (get_connection, diagnostics attachment) name the number. Normally it stays 0,
/// because the app sends the new names.
public final class StaleCounter: @unchecked Sendable {
    public static let shared = StaleCounter()

    public struct Entry: Sendable, Equatable {
        public var count: Int
        /// Value of the header (e.g. `@1762732800` or `true`)
        public var header: String
        /// `Link` with `rel="deprecation"` or `Sunset`, when the server sends one
        public var hint: String?
        public var last: Date
    }

    private let lock = NSLock()
    private var items: [String: Entry] = [:]

    public func report(_ method: String, _ path: String, header: String, hint: String?) {
        // Merge paths without ids, so /titles/tit-1 and /titles/tit-2 are one row
        let key = method + " " + path.split(separator: "/").map { $0.contains("-") && $0.contains(where: \.isNumber) ? "{id}" : String($0) }
            .joined(separator: "/")
        lock.withLock {
            var e = items[key] ?? Entry(count: 0, header: header, hint: hint, last: Date())
            e.count += 1
            e.header = header
            e.hint = hint ?? e.hint
            e.last = Date()
            items[key] = e
        }
    }

    public var snapshot: [String: Entry] { lock.withLock { items } }
    public var sum: Int { lock.withLock { items.values.reduce(0) { $0 + $1.count } } }

    public func reset() { lock.withLock { items = [:] } }
}

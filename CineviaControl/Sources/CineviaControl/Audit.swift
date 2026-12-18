import Foundation
import os

/// Audit: tool calls, authentication errors (401), pairings and service start in the unified log (subsystem = bundle id,
/// category `control`) and in a ring buffer for `get_log`.
///
///     log stream --predicate 'category == "control"' --level info
public enum Audit {
    public struct Row: Codable, Sendable, Equatable {
        public var time: String
        /// info, warning, error
        public var level: String
        public var text: String

        public init(time: String, level: String, text: String) { self.time = time; self.level = level; self.text = text }

        enum CodingKeys: String, CodingKey { case time = "time", level = "level", text }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            time = try c.decode(String.self, forKey: .time)
            level = WireValues.into(try c.decode(String.self, forKey: .level), WireValues.logLevel)
            text = try c.decode(String.self, forKey: .text)
        }

        public func encode(to encoder: any Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(time, forKey: .time)
            try c.encode(WireValues.out(level, WireValues.logLevel), forKey: .level)
            try c.encode(text, forKey: .text)
        }
    }

    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "control", category: "control")
    private static let buffer = RingBuffer(size: 500)

    public static func info(_ text: String) {
        // notice instead of info: the unified log keeps info only in memory, the audit should go to disk.
        logger.notice("\(text, privacy: .public)")
        buffer.on(Row(time: TimeFormat.text(Date()), level: "info", text: text))
    }

    public static func warningText(_ text: String) {
        logger.warning("\(text, privacy: .public)")
        buffer.on(Row(time: TimeFormat.text(Date()), level: "warning", text: text))
    }

    public static func failure(_ text: String) {
        logger.error("\(text, privacy: .public)")
        buffer.on(Row(time: TimeFormat.text(Date()), level: "error", text: text))
    }

    /// Messages of the app (not only of the control API) into the same buffer, without unified log.
    public static func app(_ text: String, level: String = "info") {
        buffer.on(Row(time: TimeFormat.text(Date()), level: level, text: text))
    }

    /// Newest last.
    public static func last(_ n: Int, filter: String? = nil) -> [Row] {
        let all = buffer.all()
        let filtered = filter.map { f in all.filter { $0.text.localizedCaseInsensitiveContains(f) } } ?? all
        return Array(filtered.suffix(max(0, n)))
    }
}

final class RingBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [Audit.Row] = []
    private let size: Int

    init(size: Int) { self.size = size }

    func on(_ z: Audit.Row) {
        lock.withLock {
            lines.append(z)
            if lines.count > size { lines.removeFirst(lines.count - size) }
        }
    }

    func all() -> [Audit.Row] { lock.withLock { lines } }
}

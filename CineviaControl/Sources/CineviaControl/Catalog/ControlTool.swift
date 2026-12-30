import CineviaMCP
import CineviaProtocol
import Foundation

/// Policy tier of a tool (like Nemeton `ToolTier`). It determines the MCP `annotations` and the minimum role, unless
/// the tool asks for its own.
public enum ToolLevel: String, Sendable, Codable, CaseIterable {
    /// Only reads, changes nothing.
    case read = "read"
    /// Changes state that can be undone (playback, user interface, settings).
    case interaction
    /// Cannot be undone (revoke access, forget server, clear history).
    case destructive

    var minimumRole: Role {
        switch self {
        case .read: .read
        case .interaction: .control
        case .destructive: .manage
        }
    }
}

/// REST mapping of a tool under `/api/v2`.
public struct Route: Sendable, Equatable {
    public enum Response: Sendable, Equatable {
        case json
        /// Binary: the field of the structure (base64) is sent as the body with this type. `header` maps further fields of
        /// the structure to headers (field -> header), e.g. the deep link of the view.
        case binary(field: String, type: String, header: [String: String] = [:])
    }

    public var method: String
    /// Relative to `/api/v2`, path parameters in braces: `/access-grants/{id}`.
    public var path: String
    public var response: Response

    public init(_ method: String, _ path: String, response: Response = .json) {
        self.method = method
        self.path = path
        self.response = response
    }

    var parameter: [String] {
        path.split(separator: "/").compactMap { t in t.hasPrefix("{") && t.hasSuffix("}") ? String(t.dropFirst().dropLast()) : nil }
    }

    /// Does `path` (without `/api/v2`) match? Returns the path parameters.
    func matches(_ request: String) -> [String: String]? {
        let a = path.split(separator: "/", omittingEmptySubsequences: true)
        let b = request.split(separator: "/", omittingEmptySubsequences: true)
        guard a.count == b.count else { return nil }
        var p: [String: String] = [:]
        for (x, y) in zip(a, b) {
            if x.hasPrefix("{") && x.hasSuffix("}") {
                p[String(x.dropFirst().dropLast())] = String(y).removingPercentEncoding ?? String(y)
            } else if x != y {
                return nil
            }
        }
        return p
    }
}

/// Who is calling right now. The service sets it per request as a task local, so the tools in the MCP core (which
/// knows nothing about it) can check the role.
public struct Caller: Sendable, Equatable {
    public var access: AccessGrant
    public var address: String?
    /// mcp, rest
    public var method: String

    @TaskLocal public static var current: Caller?
}

/// In-house codes for JSON-RPC errors (range -32010 to -32019; the 2026-07-28 specification reserves -32020 to
/// -32099).
public enum InHouseCode {
    public static let license = -32010
    public static let appStalled = -32011
    public static let legalRestriction = -32012
    public static let roleMissing = -32013
    public static let notAvailable = -32014
    /// Rate limit per token (`Throttle`); `data.retry_after_ms`. REST: 429 with Retry-After.
    public static let rateLimited = -32015
}

/// A tool of the catalog: MCP tool and REST route from one source.
public struct ControlTool: Sendable {
    public var name: String
    public var title: String
    public var description: String
    public var level: ToolLevel
    public var role: Role
    public var input: JSONValue
    public var output: JSONValue?
    public var route: Route
    public var idempotent: Bool
    /// Longest run time, then -32011 (REST 503 `app_stalled`). Independent of that the response deadline of the main
    /// thread (`MainThreadCheck.deadline`, 503 `app_not_responding`).
    public var deadline: Duration
    public var action: @Sendable (JSONValue) async throws -> ToolResult

    public init(name: String, title: String, description: String, level: ToolLevel, role: Role? = nil,
                input: JSONValue = Schemas.empty, output: JSONValue? = nil, route: Route, idempotent: Bool? = nil,
                deadline: Duration = .seconds(10), action: @escaping @Sendable (JSONValue) async throws -> ToolResult) {
        self.name = name
        self.title = title
        self.description = description
        self.level = level
        self.role = role ?? level.minimumRole
        self.input = input
        self.output = output
        self.route = route
        self.idempotent = idempotent ?? (level == .read)
        self.deadline = deadline
        self.action = action
    }

    var hints: ToolHints {
        ToolHints(readOnly: level == .read, destructive: level == .destructive, idempotent: idempotent, openWorld: false)
    }

    /// Description with role and tier at the end, so model and human see them.
    var fullDescription: String { "\(description) [tier \(level.rawValue), role \(role.rawValue), REST \(route.method) /api/v2\(route.path)]" }

    /// Runs the tool for the current caller: role, deadline, audit.
    func runFrom(_ arguments: JSONValue) async throws -> ToolResult {
        let who = Caller.current
        guard let who else {
            throw RPCError(code: InHouseCode.roleMissing, message: "No authenticated caller")
        }
        if who.access.role == .remote {
            guard RemoteScope.allows(name, arguments) else {
                Audit.warningText("\(who.method) \(name) rejected: \(who.access.name) is a remote control")
                throw RPCError(code: InHouseCode.roleMissing, message: "A remote control may only control playback",
                               data: ["required": .text(role.rawValue), "has": .text(who.access.role.rawValue)])
            }
        } else if who.access.role < role {
            Audit.warningText("\(who.method) \(name) rejected: \(who.access.name) has role \(who.access.role.rawValue), needs \(role.rawValue)")
            throw RPCError(code: InHouseCode.roleMissing, message: "Role \(role.rawValue) required, access grant has \(who.access.role.rawValue)",
                            data: ["required": .text(role.rawValue), "has": .text(who.access.role.rawValue)])
        }
        try Throttle.shared.check(who, name)
        let start = ContinuousClock.now
        do {
            let e = try await Deadline.with(deadline, name: name, mainThread: MainThreadCheck.deadline) { try await action(arguments) }
            let d = (ContinuousClock.now - start).components
            let ms = d.seconds * 1000 + d.attoseconds / 1_000_000_000_000_000
            Audit.info("\(who.method) \(name) by \(who.access.name) (\(who.address ?? "?")) -> \(e.isError ? "error: " + e.text : "ok") \(ms) ms")
            // The answer describes the screen, which a remote control may not read
            if who.access.role == .remote, name == "open_link", !e.isError { return ToolResult(structure: .object([:]), text: "Asked.") }
            return e
        } catch let f as ControlError {
            Audit.info("\(who.method) \(name) by \(who.access.name) -> \(f.code): \(f.message)")
            // Pass the server message as a code with values (protocol/messages.md): REST names it like the server in
            // detail_code/detail_values (Engine 30); the MCP core only shows the text for errors
            var data: [String: JSONValue] = ["code": .text(f.code), "status": .whole(f.status)]
            if let s = f.waitS { data["retry_after_s"] = .whole(s) }
            if let m = f.serverMessage {
                data["detail_code"] = .text(m.code)
                if !m.values.isEmpty { data["detail_values"] = .object(m.values) }
            }
            throw ToolError(f.message, data: .object(data))
        } catch {
            Audit.warningText("\(who.method) \(name) by \(who.access.name) -> \(error)")
            throw error
        }
    }

    /// As a tool for the MCP core.
    var mcp: Tool {
        let w = self
        return Tool(name: name, title: title, description: fullDescription, input: input, output: output,
                        hints: hints) { arguments, _ in try await w.runFrom(arguments) }
    }
}

/// Response deadline of the main thread (docs/engine-concurrency.md W20, Engine task 28 point 3). The app's tools run
/// on the MainActor; when the main thread is stuck, a call used to wait until the tool's deadline (10 s, minutes for
/// some) or forever. Next to every call a pulse asks the MainActor every 0.5 s; if it does not answer for `deadline`, the
/// call ends with -32011 and `data.reason` `app_not_responding` (REST 503 `app_not_responding`, Retry-After 5). A long
/// running tool with a free main thread (waiting, recordings) is not affected.
public enum MainThreadCheck {
    /// 5 s; tests set less (`MainThreadCheck.$deadline.withValue`)
    @TaskLocal public static var deadline: Duration = .seconds(5)
    /// The pulse: returns as soon as the main thread served it. Tests set a replacement (serial queue), so a blocked
    /// replacement does not hold up the suites running in parallel on the real main thread.
    @TaskLocal public static var pulse: @Sendable () async -> Void = { await MainActor.run {} }
    static let tick: Duration = .milliseconds(500)
    public static let reason = "app_not_responding"
}

enum Deadline {
    /// If `op` runs longer than `duration`, -32011 (`app_stalled`) follows. If the main thread does not answer for
    /// `mainThread`, -32011 with `reason` `app_not_responding`. The operation itself keeps running; it cannot be
    /// cancelled while it waits for the main thread.
    static func with<T: Sendable>(_ duration: Duration, name: String, mainThread: Duration? = nil,
                                 _ op: @escaping @Sendable () async throws -> T) async throws -> T {
        let once = OnceFlag<T>()
        return try await withCheckedThrowingContinuation { k in
            once.set(k)
            let work = Task {
                do { once.done(.success(try await op())) } catch { once.done(.failure(error)) }
            }
            Task {
                try? await Task.sleep(for: duration)
                if once.done(.failure(RPCError(code: InHouseCode.appStalled, message: "\(name) not finished after \(duration) (deadline of the tool)",
                                                    data: ["reason": "app_stalled", "status": 503]))) {
                    Audit.failure("\(name): deadline \(duration) exceeded, app stalled?")
                    work.cancel()
                }
            }
            if let mainThread {
                let pulse = MainThreadCheck.pulse
                Task {
                    let start = ContinuousClock.now
                    while !once.done {
                        let marker = Marker()
                        let sent = ContinuousClock.now
                        Task { await pulse(); marker.set() }
                        while !marker.present, !once.done, ContinuousClock.now - sent < mainThread {
                            try? await Task.sleep(for: .milliseconds(20))
                        }
                        if once.done { return }
                        if !marker.present {
                            let ms = { (d: Duration) in Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }
                            let since = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-Double(ms(ContinuousClock.now - sent)) / 1000))
                            let f = RPCError(code: InHouseCode.appStalled,
                                              message: "App not responding: main thread blocked for \(ms(ContinuousClock.now - sent)) ms (\(name))",
                                              data: ["reason": .text(MainThreadCheck.reason), "status": 503, "tool": .text(name),
                                                      "waited_ms": .whole(ms(ContinuousClock.now - sent)),
                                                      "call_ms": .whole(ms(ContinuousClock.now - start)), "since": .text(since)])
                            if once.done(.failure(f)) {
                                Audit.failure("\(name): main thread not responding for \(mainThread)")
                                work.cancel()
                            }
                            return
                        }
                        try? await Task.sleep(for: MainThreadCheck.tick)
                    }
                }
            }
        }
    }

    /// Answer of the main thread to a pulse
    final class Marker: @unchecked Sendable {
        private let lock = NSLock()
        private var _present = false
        var present: Bool { lock.withLock { _present } }
        func set() { lock.withLock { _present = true } }
    }

    final class OnceFlag<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var k: CheckedContinuation<T, Error>?
        private var _done = false
        var done: Bool { lock.withLock { _done } }

        func set(_ k: CheckedContinuation<T, Error>) { lock.withLock { self.k = k } }

        @discardableResult
        func done(_ r: Result<T, Error>) -> Bool {
            let k: CheckedContinuation<T, Error>? = lock.withLock {
                guard !_done else { return nil }
                _done = true
                return self.k
            }
            guard let k else { return false }
            k.resume(with: r)
            return true
        }
    }
}

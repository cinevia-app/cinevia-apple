import CineviaMCP
import Foundation

/// Rate limit per token and tool class (token bucket): `search` every 150 ms, `get_state` once
/// per second, everything else 20 per second. A small reserve allows short bursts (two requests in a row), after
/// that the rate applies. Too fast: `InHouseCode.rateLimited`, REST 429 with Retry-After.
/// The server path is exempt; the media library server throttles it itself.
public final class Throttle: @unchecked Sendable {
    public struct ThrottleClass: Sendable, Equatable {
        /// Interval between two tokens.
        public var distance: TimeInterval
        /// Largest reserve.
        public var burst: Double
    }

    public static let search = ThrottleClass(distance: 0.150, burst: 2)
    public static let state = ThrottleClass(distance: 1, burst: 2)
    /// State for a paired remote control, which shows the position and answers to every press
    public static let remoteState = ThrottleClass(distance: 0.250, burst: 4)
    /// Invitations from a remote control: each one puts a question on this screen
    public static let remoteLink = ThrottleClass(distance: 30, burst: 2)
    public static let otherwise = ThrottleClass(distance: 0.050, burst: 20)
    public static let shared = Throttle()

    private let lock = NSLock()
    private var bucket: [String: (markers: Double, snapshot: Date)] = [:]
    var now: () -> Date = Date.init
    public var active = true

    public init() {}

    public static func throttleClass(_ tool: String) -> ThrottleClass {
        switch tool {
        case "search": search
        case "get_state": state
        default: otherwise
        }
    }

    /// Takes a token; without a token the waiting time in seconds until the next one.
    public func take(access: String, tool: String, remote: Bool = false) -> TimeInterval? {
        guard active else { return nil }
        let k = switch (remote, tool) {
        case (true, "get_state"): Self.remoteState
        case (true, "open_link"): Self.remoteLink
        default: Self.throttleClass(tool)
        }
        let key = access + "|" + (k == Self.otherwise ? "*" : tool)
        return lock.withLock {
            let t = now()
            var e = bucket[key] ?? (k.burst, t)
            e.markers = min(k.burst, e.markers + t.timeIntervalSince(e.snapshot) / k.distance)
            e.snapshot = t
            defer { bucket[key] = e }
            if e.markers >= 1 {
                e.markers -= 1
                return nil
            }
            return (1 - e.markers) * k.distance
        }
    }

    /// Throws `InHouseCode.rateLimited` when the caller is too fast.
    func check(_ who: Caller, _ tool: String) throws {
        guard who.method != "server", let waitFor = take(access: who.access.id, tool: tool, remote: who.access.role == .remote) else { return }
        let ms = Int((waitFor * 1000).rounded(.up))
        Audit.warningText("\(who.method) \(tool) from \(who.access.name) throttled, wait \(ms) ms")
        throw RPCError(code: InHouseCode.rateLimited, message: "Too many calls of \(tool), try again in \(ms) ms",
                        data: ["retry_after_ms": .whole(ms)])
    }
}

/// Frequent images need the role `control` (owner 24.11.2026): single images stay at `read`; if an access grant with
/// role `read` fetches more than 1 image per second via REST, counted over a sliding 10 s (i.e. the eleventh image in
/// 10 s), the app answers 429 `too_many_images` with Retry-After. A live image (cockpit) therefore needs `control`.
/// MCP is unchanged (only the general rate limit applies there).
public final class FramePacer: @unchecked Sendable {
    public static let shared = FramePacer()
    public static let window: TimeInterval = 10
    public static let atMost = 10

    private let lock = NSLock()
    private var times: [String: [Date]] = [:]
    var now: () -> Date = Date.init

    public init() {}

    /// Counts an image for the access grant; without room in the window the waiting time in seconds.
    public func take(access: String) -> TimeInterval? {
        lock.withLock {
            let t = now()
            var l = (times[access] ?? []).filter { t.timeIntervalSince($0) < Self.window }
            defer { times[access] = l }
            if l.count >= Self.atMost, let first = l.first { return max(0.1, Self.window - t.timeIntervalSince(first)) }
            l.append(t)
            return nil
        }
    }

    /// Before `screenCapture` and `get_view_image`: throws 429 `too_many_images` for read access grants via REST.
    public func check() throws {
        guard let who = Caller.current, who.method == "rest", who.access.role < .control else { return }
        guard let waitFor = take(access: who.access.id) else { return }
        let s = Int(waitFor.rounded(.up))
        Audit.warningText("rest image from \(who.access.name) rejected: more than \(Self.atMost) images in \(Int(Self.window)) s with role read")
        throw ControlError("too_many_images", "More than 1 image per second (\(Self.atMost) in \(Int(Self.window)) s) needs the role control; "
                           + "this access grant has read. Try again in \(s) s, or ask less often.", status: 429, waitS: s)
    }
}

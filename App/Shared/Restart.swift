import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Announced restart (task Engine 26, item 3; server session 42, extension `restart_announcement`). Before every
// restart (so far: installing an update) the server sends `server.restart_announced` with `seconds` (10, with a
// running stream 30) to every event stream, also right after opening with the remaining time; if the installation
// fails, `server.restart_canceled` follows. The app shows "Server restarts in n s" over playback and in the library,
// playback holds the position and reconnects (the engine waits up to 5 min instead of 60 s), the library reloads
// fresh after the return (ConnectionWatchdog).
//
// Where the events come from: if the app is paired as a device, from the stream of the server path (`DevicePath`,
// filter extended by `server.`; no second stream to the Pi). Without a device account (token by hand, tests) the app
// keeps its own stream with `types=server.,match.changed`, but only if the server names the extension. The same
// stream brings `match.changed` (Matching.swift, `AppUI.matchingChanged`).

@Observable @MainActor
final class RestartDisplay {
    enum State: String {
        case none
        /// Announced, the time is running
        case announced
        /// The time is up: the server installs and restarts until it answers again
        case running
    }

    private(set) var state: State = .none
    /// Earliest time of the restart (this device's clock: receipt + `seconds`)
    private(set) var scheduled_at: Date?
    private(set) var version: String?
    private(set) var reason: String?
    private(set) var announced = 0
    private(set) var cancelled = 0
    /// Restarts after which the server answered again
    private(set) var recovered = 0
    /// Duration from the announcement to the return (seconds)
    private(set) var lastDuration: Double?
    private(set) var lastEnd: Date?
    /// Where the events come from: device (server path), own (own stream), off
    private(set) var stream = "off"
    /// Already reopened by itself after this restart (at most once per announcement)
    @ObservationIgnored var resumed = false

    /// How long the engine waits for the server during an announced restart (otherwise 60 s): installing and starting
    /// on the Pi take longer than an ordinary restart, and it is announced, so it will come back.
    static let bridgePeriod: TimeInterval = 300
    /// Without a return the announcement counts as done after this time (the notice should not stay forever)
    static let atMost: TimeInterval = 900
    /// The server never went away after the announcement: after this time the notice is done
    static let noOutageWindow: TimeInterval = 90

    @ObservationIgnored private weak var server: ServerConnection?
    @ObservationIgnored private weak var ui: AppUI?
    @ObservationIgnored private weak var method: DevicePath?
    @ObservationIgnored private weak var session: AppSession?
    @ObservationIgnored private var flow: Task<Void, Never>?
    @ObservationIgnored private var ownStream: Task<Void, Never>?
    @ObservationIgnored private var previousDeadline: TimeInterval?
    @ObservationIgnored private var beginning: Date?
    @ObservationIgnored private var streamBroken = false
    /// For tests (`-restart-tick`): interval of the probes after the announcement
    @ObservationIgnored var tick: Double = 2

    var active: Bool { state != .none }

    func start(server: ServerConnection, ui: AppUI, method: DevicePath, session: AppSession) {
        self.server = server
        self.ui = ui
        self.method = method
        self.session = session
        method.serverEvent = { [weak self] e in self?.event(e) }
        checkStream()
    }

    // MARK: Event stream

    /// At launch, after pairing or a server switch, in the foreground and after the server returns: is the own stream
    /// needed?
    func checkStream() {
        guard let server else { return }
        if server.account != nil {
            ownStream?.cancel()
            ownStream = nil
            stream = "device"
            return
        }
        guard server.paired, server.client != nil else {
            ownStream?.cancel()
            ownStream = nil
            stream = "off"
            return
        }
        guard ownStream == nil else { return }
        ownStream = Task { [weak self] in await self?.keepStream() }
    }

    /// In the background iOS and tvOS close the connection anyway
    func pauseControl() {
        ownStream?.cancel()
        ownStream = nil
        if stream == "own" { stream = "off" }
    }

    private func keepStream() async {
        let waitFor: [Double] = [5, 10, 30, 60]
        var attempt = 0
        while !Task.isCancelled {
            guard let server, server.account == nil, server.paired, let c = server.client else { break }
            do {
                // Only if the server names the extension (no stream to older servers)
                let a = try await c.json(ServerDetails.self, "GET", "/server")
                guard a.extensions.contains(where: { $0.rawValue == "restart_announcement" }) else {
                    stream = "off"
                    LaunchArguments.log("RESTART no event stream: server without restart_announcement")
                    break
                }
                stream = "own"
                // Plus identification changes (other device, lookup): title, images and search fresh (Matching.swift)
                for try await e in c.events(types: ["server.", "match.changed"], lastID: nil) {
                    attempt = 0
                    event(e)
                }
                if Task.isCancelled { return }
                streamBroken = true
            } catch {
                if Task.isCancelled { return }
                streamBroken = true
            }
            try? await Task.sleep(for: .seconds(waitFor[min(attempt, waitFor.count - 1)]))
            attempt += 1
        }
        if !Task.isCancelled { ownStream = nil }
    }

    /// An event `server.…` or `match.changed` (from the server path or the own stream)
    func event(_ e: SSEEvent) {
        guard let w = try? JSONValue.readInto(Data(e.data.utf8)) else { return }
        let data = w["data"] ?? w
        switch e.type {
        case "server.restart_announced":
            // `seconds` is the remaining time at delivery (the server restates it for streams opened late); the
            // absolute time `scheduled_at` depends on the server's clock and only serves as a fallback
            var sec = data["seconds"]?.number
            if sec == nil, let scheduled_at = data["scheduled_at"]?.text.flatMap(ServerConnection.timestamp) { sec = scheduled_at.timeIntervalSinceNow }
            announce(seconds: sec ?? 10, version: data["version"]?.text, reason: data["reason"]?.text)
        case "server.restart_canceled":
            callOff(reason: data["reason"]?.text)
        case "match.changed":
            if let id = data["title_id"]?.text, let server { ui?.matchingChanged([id], server: server, from: "event") }
        default:
            break
        }
    }

    func announce(seconds: Double, version: String?, reason: String?) {
        let s = max(0, min(seconds, 3600))
        let new = Date().addingTimeInterval(s)
        if state == .none {
            announced += 1
            beginning = Date()
            resumed = false
            streamBroken = false
            // Playback should bridge the restart: extend the engine's deadline until it is over
            let network = NetworkReconnect.shared
            if previousDeadline == nil { previousDeadline = network.deadline }
            network.deadline = max(network.deadline, s + Self.bridgePeriod)
        } else if state == .running {
            // The server is already at it; a late repetition changes nothing
            return
        }
        state = .announced
        scheduled_at = new
        self.version = version
        self.reason = reason
        LaunchArguments.log("RESTART announced in \(Int(s.rounded())) s (\(reason ?? "-")\(version.map { ", version \($0)" } ?? ""))")
        flow?.cancel()
        flow = Task { [weak self] in await self?.history(to: new) }
    }

    func callOff(reason: String?) {
        guard state != .none else { return }
        cancelled += 1
        flow?.cancel()
        flow = nil
        LaunchArguments.log("RESTART canceled (\(reason ?? "-"))")
        stop(recovered: false)
        if session?.playing != true {
            ui?.showNotice(String(localized: "The server is not restarting after all."), identifier: "restart_cancelled", seconds: 6)
        }
    }

    /// Wait until the given time, then probe until the server was gone and answers again
    private func history(to: Date) async {
        let rest = to.timeIntervalSinceNow
        if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        guard !Task.isCancelled else { return }
        state = .running
        let start = Date()
        var wasGone = false
        while !Task.isCancelled, Date().timeIntervalSince(start) < Self.atMost {
            await ui?.connection.tryNow()
            if Task.isCancelled { return }
            let separated = ui?.connection.separated ?? false
            // A broken event stream also indicates the restart (a restart between two probes)
            let connectionLost = streamBroken || (stream == "device" && method.map { $0.running && $0.status != .connected } == true)
            if separated || connectionLost { wasGone = true }
            if wasGone, !separated { break }
            if !wasGone, Date().timeIntervalSince(start) > Self.noOutageWindow { break }
            try? await Task.sleep(for: .seconds(tick))
        }
        guard !Task.isCancelled else { return }
        LaunchArguments.log("RESTART \(wasGone ? "over, server back" : "did not happen") after \(Int(Date().timeIntervalSince(beginning ?? start))) s")
        flow = nil
        stop(recovered: wasGone)
        if wasGone, session?.playing != true {
            ui?.showNotice(String(localized: "The server is running again."), identifier: "restart_done", seconds: 6)
        }
    }

    private func stop(recovered present: Bool) {
        state = .none
        scheduled_at = nil
        lastEnd = Date()
        lastDuration = beginning.map { Date().timeIntervalSince($0) }
        if present { recovered += 1 }
        // The engine may still be reconnecting (next attempt up to 16 s later): only revert the long deadline after that
        if let before = previousDeadline {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(present ? 60 : 0))
                // Announced again in the meantime: the long deadline stays, the original one stays remembered
                guard let self, self.state == .none else { return }
                NetworkReconnect.shared.deadline = before
                self.previousDeadline = nil
            }
        }
        checkStream()
    }

    // MARK: Display

    func text(_ now: Date = Date()) -> String? {
        switch state {
        case .none:
            return nil
        case .announced:
            let n = scheduled_at.map { max(0, Int($0.timeIntervalSince(now).rounded(.up))) } ?? 0
            return n > 0 ? String(localized: "Server restarts in \(n) s") : String(localized: "Server is restarting …")
        case .running:
            return String(localized: "Server is restarting …")
        }
    }

    /// For control (`get_connection`, field `restart`)
    func json() -> JSONValue {
        var o: [String: JSONValue] = [
            "state": .text(state.rawValue),
            "announced": .whole(announced),
            "cancelled": .whole(cancelled),
            "again_present": .whole(recovered),
            "power": .text(stream),
            "deadline_playback": .number(NetworkReconnect.shared.deadline),
        ]
        o["in_seconds"] = state == .announced ? scheduled_at.map { .number(max(0, ($0.timeIntervalSinceNow * 10).rounded() / 10)) } ?? .null : .null
        o["scheduled_at"] = scheduled_at.map { .text(ConnectionWatchdog.iso($0)) } ?? .null
        o["version"] = version.map(JSONValue.text) ?? .null
        o["reason"] = reason.map(JSONValue.text) ?? .null
        o["last_duration"] = lastDuration.map { .number(($0 * 10).rounded() / 10) } ?? .null
        o["text"] = text().map(JSONValue.text) ?? .null
        return .object(o)
    }
}

/// Notice "Server restarts in n s": over the library and over playback, not focusable
struct RestartBar: View {
    let display: RestartDisplay
    var overVideo = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { z in
            if let t = display.text(z.date) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath").accessibilityHidden(true)
                    Text(t).monospacedDigit()
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(overVideo ? AnyShapeStyle(.black.opacity(0.6)) : AnyShapeStyle(.regularMaterial), in: Capsule())
                .foregroundStyle(overVideo ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .padding(.top, overVideo ? 44 : 8)
                .accessibilityElement(children: .combine)
                .identifier("restart_announced")
            }
        }
        .allowsHitTesting(false)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

@MainActor
enum RestartBridge {
    /// Playback failed during or shortly after an announced restart (the engine gave up, or the new server no longer
    /// accepts the address's old access grant): wait until the server is back and reopen the same title at the same
    /// position. At most once per announcement; if that fails too, the error stays with "Try Again".
    @discardableResult
    static func check(server: ServerConnection, session: AppSession, engine: PlaybackEngine, settings: AppSettings,
                       ui: AppUI) async -> Bool {
        let n = ui.restart
        guard case .failed = engine.state, let t = session.titleID, !n.resumed,
              n.active || n.lastEnd.map({ Date().timeIntervalSince($0) < 120 }) == true else { return false }
        n.resumed = true
        LaunchArguments.log("RESTART playback \(t) failed, reopening after the return")
        let end = Date().addingTimeInterval(RestartDisplay.atMost)
        while n.active, Date() < end { try? await Task.sleep(for: .seconds(1)) }
        guard case .failed = engine.state, session.titleID == t else { return false }
        PlaybackRetry.retry(server: server, session: session, engine: engine, settings: settings,
                                   connection: ui.connection)
        return true
    }
}

import CineviaMCP
import CineviaProtocol
import Foundation
import Observation

/// The server path: the app is paired with the media library server as a device (device_id + token from the
/// pairing), keeps `/events` open and runs `device.command` with the same catalog as the direct
/// control API. It reports its state via `PUT /devices/{id}/state`: immediately on a status
/// change, otherwise at most once per second.
///
/// As long as the SSE connection stands, the device counts as `connected` at the server. `pauseControl` reports
/// the last state and closes it; the server then sees the device as unreachable
/// (`device.separated`, commands to it get 409).
@MainActor @Observable
public final class DevicePath {
    public enum Status: Equatable, Sendable {
        case off
        case isConnecting
        case connected
        /// Connection lost, next attempt in `seconds`.
        case waiting(seconds: Int, reason: String)
        /// Deliberately paused (background, user).
        case paused(String)
        /// Token or device unknown: pair again.
        case rejected(String)

        public var text: String {
            switch self {
            case .off: "off"
            case .isConnecting: "connecting"
            case .connected: "connected"
            case .waiting(let s, let g): "disconnected (\(g)), retrying in \(s) s"
            case .paused(let g): "paused (\(g))"
            case .rejected(let g): "rejected (\(g))"
            }
        }
    }

    /// Device access at the server.
    public struct Account: Sendable, Equatable {
        public var address: String
        public var fingerprint: String?
        public var token: String
        public var deviceID: String

        public init(address: String, fingerprint: String?, token: String, deviceID: String) {
            self.address = address
            self.fingerprint = fingerprint
            self.token = token
            self.deviceID = deviceID
        }

        var client: LibraryClient { LibraryClient(address: address, fingerprint: fingerprint, token: token) }
    }

    public private(set) var status: Status = .off
    /// Last executed command (display, tests).
    public private(set) var lastCommand: String?
    public private(set) var lastError: String?
    /// Number of state reports to the server.
    public private(set) var messages = 0

    @ObservationIgnored private let app: any AppControl
    @ObservationIgnored private let catalog: @MainActor () -> ControlCatalog
    @ObservationIgnored private var account: Account?
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var reporter: Task<Void, Never>?
    @ObservationIgnored private var lastID: String?
    @ObservationIgnored private var reported: PlaybackState?
    @ObservationIgnored private var reportedAt: ContinuousClock.Instant?
    /// Interval of the state check; the server still gets at most one report per `minimumInterval`.
    @ObservationIgnored var tick: Duration = .milliseconds(250)
    @ObservationIgnored var minimumInterval: Duration = .seconds(1)
    /// Events `server.…` from the same stream (restart announcement, extension `restart_announcement`): the app
    /// shows "server restarts in n s". The server sends them to every stream; the filter adds `server.`.
    /// Likewise `match.changed` (another device or the sync changed a matching): the app reloads
    /// titles, checklist, images and library, without a restart.
    @ObservationIgnored public var serverEvent: (@MainActor (SSEEvent) -> Void)?
    /// Filter of the event stream (prefix allowed)
    static let eventTypes = ["device.command", "server.", "match.changed"]
    /// Like the app's probes when the server is gone (ConnectionWatchdog): 2, 4, 8 … 60 s
    @ObservationIgnored var waitTimes: [Int] = [2, 4, 8, 16, 32, 60]

    /// The server is a caller with role `control`: it only passes through control commands and starts.
    static let serverAccess = AccessGrant(id: "server", name: "Media server", role: .control, created: Date(), expiry: nil,
                                     origin: "server", salt: Data(), checksum: Data())

    public init(app: any AppControl, catalog: @escaping @MainActor () -> ControlCatalog) {
        self.app = app
        self.catalog = catalog
    }

    public var running: Bool { connection != nil }

    /// Connects (or reconnects) with this account. Returns immediately; the state is in `status`.
    public func start(_ k: Account) {
        if account != k { lastID = nil }
        account = k
        connection?.cancel()
        reporter?.cancel()
        lastError = nil
        status = .isConnecting
        connection = Task { [weak self] in await self?.keepConnection(k) }
        reporter = Task { [weak self] in await self?.reportLoop(k) }
    }

    /// Reports the last state and closes the connection. The server then sees the device as
    /// disconnected. `start` with the same account continues (with Last-Event-ID).
    public func pauseControl(_ reason: String) async {
        guard let k = account, connection != nil else {
            status = account == nil ? .off : .paused(reason)
            return
        }
        connection?.cancel()
        reporter?.cancel()
        connection = nil
        reporter = nil
        status = .paused(reason)
        await report(k, forced: true)
        Audit.info("Server path paused: \(reason)")
    }

    /// Forgets the account (server disconnected).
    public func stop() {
        connection?.cancel()
        reporter?.cancel()
        connection = nil
        reporter = nil
        account = nil
        lastID = nil
        reported = nil
        status = .off
    }

    // MARK: Connection

    private func keepConnection(_ k: Account) async {
        var attempt = 0
        while !Task.isCancelled {
            status = .isConnecting
            do {
                try await reportCapabilities(k)
                let stream = k.client.events(types: Self.eventTypes, lastID: lastID) { [weak self] in
                    Task { @MainActor in
                        guard let self, !Task.isCancelled, self.account == k, self.connection != nil else { return }
                        self.status = .connected
                        Audit.info("Server-Weg verbunden: \(k.address) als \(k.deviceID)")
                        await self.report(k, forced: true)
                    }
                }
                for try await e in stream {
                    attempt = 0
                    if let id = e.id { lastID = id }
                    await process(e, k)
                }
                if Task.isCancelled { return }
                throw ControlError("server_error", "Event stream ended", status: 502)
            } catch {
                if Task.isCancelled { return }
                let f = error as? ControlError
                lastError = f?.message ?? "\(error)"
                if let f, [401, 403, 404].contains(f.status) {
                    status = .rejected(f.message)
                    Audit.warningText("Server-Weg abgelehnt: \(f.message)")
                    connection = nil
                    reporter?.cancel()
                    return
                }
                let s = waitTimes[min(attempt, waitTimes.count - 1)]
                attempt += 1
                status = .waiting(seconds: s, reason: f?.message ?? "\(error)")
                try? await Task.sleep(for: .seconds(s))
            }
        }
    }

    /// Capabilities from the engine to the device at the server (`PATCH /devices/{id}`). 401/403 means pair
    /// again. Everything else does not block the connection, also 404: servers without `/devices` routes (the
    /// Pi server, as of 08.11.2026) answer "Unknown path" there. The path detects a deleted device
    /// by the SSE connection (401/403/404 there). The server has the capabilities from the pairing.
    private func reportCapabilities(_ k: Account) async throws {
        guard let f = app.device().capabilities else { return }
        do {
            _ = try await k.client.sendMessage("PATCH", "/devices/\(k.deviceID)", body: try JSONEncoder().encode(DeviceChange(capabilities: f)))
        } catch let e as ControlError where ![401, 403].contains(e.status) {
            lastError = "Capabilities not reported: \(e.message)"
            Audit.warningText("Capabilities not reported: \(e.message)")
        }
    }

    // MARK: Commands

    private func process(_ e: SSEEvent, _ k: Account) async {
        if e.type.hasPrefix("server.") || e.type == EventType.matchingChanged.rawValue {
            serverEvent?(e)
            return
        }
        guard e.type == EventType.deviceCommand.rawValue else { return }
        guard let w = try? JSONValue.readInto(Data(e.data.utf8)), case let data = w["data"] ?? w else {
            Audit.warningText("Server path: event \(e.id ?? "?") unreadable")
            return
        }
        guard data["device_id"]?.text == k.deviceID, let command = data["command"], command.object != nil else { return }
        let commandID = data["command_id"]?.text ?? e.id ?? "?"
        await runFrom(command, id: commandID)
        await report(k, forced: true)
    }

    /// `start` (PlaybackStart) becomes start_playback (+ select_subtitles), everything else is a
    /// ControlCommand for control_playback. Run with caller "server", role control.
    func runFrom(_ command: JSONValue, id: String) async {
        let kind = command["command"]?.text ?? "?"
        lastCommand = "\(id) \(kind)"
        var steps: [(String, JSONValue)] = []
        if kind == "start" {
            var a: [String: JSONValue] = [:]
            for (from, after) in [("title_id", "title_id"), ("file_id", "file_id"), ("position", "position"),
                                ("audio_track", "audio_track"), ("audio_language", "audio_language")] {
                if let v = command[from], !v.isZero { a[after] = v }
            }
            steps.append(("start_playback", .object(a)))
            if let s = command["subtitle_track"], !s.isZero {
                steps.append(("select_subtitles", ["track": s]))
            } else if let s = command["subtitle_language"], !s.isZero {
                steps.append(("select_subtitles", ["language": s]))
            }
        } else {
            steps.append(("control_playback", command))
        }
        let kat = catalog()
        let who = Caller(access: Self.serverAccess, address: account?.address, method: "server")
        for (name, arguments) in steps {
            guard let w = kat.tool(name) else {
                lastError = "Tool \(name) missing"
                return
            }
            do {
                let e = try await Caller.$current.withValue(who) { try await w.runFrom(arguments) }
                if e.isError {
                    lastError = "\(kind): \(e.text)"
                    return
                }
            } catch {
                lastError = "\(kind): \((error as? ToolError)?.message ?? "\(error)")"
                return
            }
        }
        lastError = nil
    }

    // MARK: State

    private func reportLoop(_ k: Account) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: tick)
            if status == .connected { await report(k, forced: false) }
        }
    }

    /// Reports the state when it changed: status changes immediately, otherwise at most once per
    /// `minimumInterval`. `forced`: after commands, when connecting and when pausing.
    func report(_ k: Account, forced: Bool) async {
        let z = app.state()
        let now = ContinuousClock.now
        if !forced, let g = reported {
            if Self.equal(g, z) { return }
            let change = g.status != z.status
            if !change, let u = reportedAt, now - u < minimumInterval { return }
        }
        reported = z
        reportedAt = now
        do {
            _ = try await k.client.sendMessage("PUT", "/devices/\(k.deviceID)/state", body: try JSONEncoder().encode(z), deadline: 5)
            messages += 1
        } catch {
            lastError = "State not reported: \((error as? ControlError)?.message ?? "\(error)")"
        }
    }

    /// Equal except for the time of the report.
    static func equal(_ a: PlaybackState, _ b: PlaybackState) -> Bool {
        var x = a, y = b
        x.time = ""
        y.time = ""
        return x == y
    }
}

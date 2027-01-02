import CineviaEngine
import CineviaProtocol
import CineviaControl
import Foundation
import SwiftUI

// Server gone and back (task Engine 12, item 1). If the paired server restarts (the owner deploys roughly once
// an hour) or is unreachable, the library stays usable from the last state: tiles from the
// catalog on disk, detail pages, Continue Watching and watchlist from `ResponseDisk`. A quiet bar says
// "Server unreachable, trying again". The watchdog probes the server with `GET /health` (without token; older
// servers without the endpoint with `GET /server`) at intervals of 2, 4, 8, 16, 32, 60 s (then every 60 s); meanwhile `ServerReachability` rejects all other requests without network. If the probe
// gets through, the app reloads catalog, Continue Watching, watchlist and the open detail page and reports the progress
// that was left over during the outage. Playback reconnects by itself (HTTPByteSource, up to 60 s).

/// State of the connection to the paired server
@Observable @MainActor
final class ConnectionWatchdog {
    enum State: String {
        /// Responses arrive (or nothing experienced yet)
        case connected
        /// Connection failed, probes running
        case separated
        /// A probe is running right now
        case check
    }

    private(set) var state: State = .connected
    private(set) var lastError: String?
    /// Disconnected since when
    private(set) var since: Date?
    /// When the next probe is due
    private(set) var nextAttempt: Date?
    /// Probes since the disconnect
    private(set) var attempts = 0
    /// How often the server was gone and came back since launch
    private(set) var interruptions = 0
    private(set) var returnedAt: Date?
    /// Duration of the last interruption in seconds
    private(set) var lastDuration: Double?

    /// Probe intervals in seconds: 2, 4, 8, 16, 32, 60, then 60
    nonisolated static let distances: [Double] = [2, 4, 8, 16, 32, 60]

    /// What to probe with (task Engine 13, item 2): `GET /health` without token (light for the Pi: no catalog, no
    /// load measurement) if the server supports it; otherwise `GET /server`
    enum ProbePath: String, Sendable {
        /// still unknown: /health first, on 404 once back to /server
        case unknown
        case health
        case server

        var path: String { self == .server ? "/server" : "/health" }
    }

    /// Probe path per server (key): from `GET /server` (cinevia-server from 0.2.0) or from the first probe (404 -> /server)
    private(set) static var probePaths: [String: ProbePath] = [:]
    /// The app's watchdog (HUD)
    static weak var shared: ConnectionWatchdog?

    /// Capability from the self-description: this project's server has /health from 0.2.0
    static func rememberCapability(_ a: ServerDetails, key: String) {
        guard probePaths[key] != .server || a.software?.name == "cinevia-server" else { return }
        if a.extensions.contains(where: { $0.rawValue == "health" }) {
            // Server from 7b67be9 (and anyone carrying the name): GET /health listed
            probePaths[key] = .health
        } else if a.software?.name == "cinevia-server", let v = a.software?.version, v.compare("0.2.0", options: .numeric) != .orderedAscending {
            probePaths[key] = .health
        } else if ([a.protocolVersion] + a.protocolVersions).contains(where: knowsHealth) {
            // Protocol from 1.0.0-rc.1 (also the sample server from submodule fe2d144)
            probePaths[key] = .health
        }
    }

    /// Protocol version with `GET /health`: 1.0.0-rc.* and every version from 1.0.0 without a pre-release tag
    static func knowsHealth(_ v: String) -> Bool {
        let parts = v.split(separator: "-", maxSplits: 1).map(String.init)
        guard let core = parts.first, core.compare("1.0.0", options: .numeric) != .orderedAscending else { return false }
        if core.compare("1.0.0", options: .numeric) == .orderedDescending { return true }
        return parts.count == 1 || parts[1].hasPrefix("rc")
    }

    /// Probe path of the registered server (HUD, get_connection)
    var probePath: ProbePath { server?.key.flatMap { Self.probePaths[$0] } ?? .unknown }
    /// Probes since launch per path (get_connection)
    private(set) var probesPerPath: [String: Int] = [:]

    /// A probe without token using the server's path; 404 on /health counts as a response, after that it probes /server.
    /// Returns the path used; throws on connection errors (those are reported by ServerErreichbarkeit).
    @discardableResult
    func probe(_ e: ServerConnection.Registered, deadline: Double = 5) async throws -> String {
        let c = LibraryClient(address: e.address, fingerprint: e.fingerprint, check: true)
        let method = Self.probePaths[e.key] ?? .unknown
        if method != .server {
            do {
                _ = try await c.sendMessage("GET", "/health", deadline: deadline)
                Self.probePaths[e.key] = .health
                probesPerPath["/health", default: 0] += 1
                return "/health"
            } catch let f as ControlError where f.status == 404 {
                // The server answered (so reachable); it just does not know the endpoint: /server from now on. No
                // second request afterwards, the response already counts as a return (ServerErreichbarkeit)
                Self.probePaths[e.key] = .server
                probesPerPath["/health", default: 0] += 1
                LaunchArguments.log("CONNECTION \(e.name) does not know /health, probing with /server from now on")
                return "/health"
            }
        }
        do {
            _ = try await c.sendMessage("GET", "/server", deadline: deadline)
        } catch let f as ControlError where !f.isConnectionError && f.code != "fingerprint" {
            // From outside nothing answers without a token (401); it answered nevertheless
        }
        probesPerPath["/server", default: 0] += 1
        return "/server"
    }

    /// What happens after the return (UI: reload, report progress afterwards)
    @ObservationIgnored var onReturn: [@MainActor () async -> Void] = []
    @ObservationIgnored private var server: ServerConnection?
    @ObservationIgnored private var probe: Task<Void, Never>?
    @ObservationIgnored private var observer: UUID?
    /// For tests (launch argument `-connection-distance <s>`): shorten the intervals
    @ObservationIgnored var intervalFactor: Double = 1

    var separated: Bool { state != .connected }

    func start(_ server: ServerConnection) {
        self.server = server
        Self.shared = self
        guard observer == nil else { return }
        observer = ServerReachability.shared.observe { address, snapshot in
            Task { @MainActor [weak self] in self?.change(address, snapshot) }
        }
    }

    private func change(_ address: String, _ snapshot: ServerReachability.Status) {
        guard let own = server?.entered?.address, address == own else { return }
        if snapshot.separated {
            guard state == .connected else { lastError = snapshot.failure; return }
            state = .separated
            lastError = snapshot.failure
            since = snapshot.since
            attempts = 0
            LaunchArguments.log("CONNECTION lost: \(snapshot.failure ?? "-")")
            plane()
        } else if state != .connected {
            back()
        }
    }

    /// Another server registered (server picker): take over the new one's state, without the return tasks (the library
    /// loads `AppUI.serverChanged` itself)
    func serverChanged() {
        probe?.cancel()
        probe = nil
        attempts = 0
        nextAttempt = nil
        guard let a = server?.entered?.address, let s = ServerReachability.shared.snapshot(a), s.separated else {
            state = .connected
            since = nil
            lastError = nil
            return
        }
        state = .separated
        since = s.since
        lastError = s.failure
        plane()
    }

    /// Next probe after the interval for `attempts`
    private func plane() {
        probe?.cancel()
        let i = min(attempts, Self.distances.count - 1)
        let s = Self.distances[i] * intervalFactor
        nextAttempt = Date().addingTimeInterval(s)
        probe = Task { [weak self] in
            try? await Task.sleep(for: .seconds(s))
            guard !Task.isCancelled else { return }
            await self?.check()
        }
    }

    /// Probe immediately (control, "Try Again" of playback); otherwise as scheduled. Connected: a probe that
    /// reports the disconnect on a connection error (ServerErreichbarkeit), like any other request.
    func tryNow() async {
        if state == .connected {
            guard let e = server?.entered else { return }
            _ = try? await probe(e)
            return
        }
        guard state == .separated else { return }
        probe?.cancel()
        await check()
    }

    private func check() async {
        guard let e = server?.entered, state != .connected else { return }
        state = .check
        attempts += 1
        nextAttempt = nil
        do {
            try await probe(e)
            // `ServerReachability` reports the response as connected; the observer calls `back` (here right away, in case
            // the observer has not run yet)
            if state != .connected { back() }
        } catch {
            guard state == .check else { return }
            // Left home or came back: the same server at its other address
            if await server?.chooseAddress() == true { return addressChanged() }
            guard state == .check else { return }
            state = .separated
            lastError = ServerReachability.shared.snapshot(e.address)?.failure ?? (error as? ControlError)?.message
            LaunchArguments.log("CONNECTION probe \(attempts) failed: \(lastError ?? "-")")
            plane()
        }
    }

    /// The server is now reached at another address and answers there
    func addressChanged() {
        if state != .connected { back() }
    }

    private func back() {
        probe?.cancel()
        probe = nil
        let duration = since.map { Date().timeIntervalSince($0) }
        state = .connected
        nextAttempt = nil
        interruptions += 1
        returnedAt = Date()
        lastDuration = duration
        LaunchArguments.log("CONNECTION back after \(attempts) probes, \(Int(duration ?? 0)) s")
        since = nil
        let tasks = onReturn
        Task { @MainActor in for a in tasks { await a() } }
    }

    /// For the control (`get_connection`)
    func json(playback: NetworkReconnect.Status?) -> JSONValue {
        var o: [String: JSONValue] = [
            "state": .text(state.rawValue),
            "attempts": .whole(attempts),
            "interruptions": .whole(interruptions),
            "intervals": .list(Self.distances.map { .number($0 * intervalFactor) }),
            "server": server?.entered.map { .text($0.address) } ?? .null,
            "probe": .text(probePath == .server ? "/server" : "/health"),
            "probe_path": .text(probePath.rawValue),
            "samples_per_path": .object(probesPerPath.mapValues { .whole($0) }),
        ]
        o["last_error"] = lastError.map(JSONValue.text) ?? .null
        o["since"] = since.map { .text(ConnectionWatchdog.iso($0)) } ?? .null
        o["next_attempt"] = nextAttempt.map { .text(ConnectionWatchdog.iso($0)) } ?? .null
        o["next_attempt_in"] = nextAttempt.map { .number(max(0, ($0.timeIntervalSinceNow * 10).rounded() / 10)) } ?? .null
        o["return"] = returnedAt.map { .text(ConnectionWatchdog.iso($0)) } ?? .null
        o["last_duration"] = lastDuration.map { .number(($0 * 10).rounded() / 10) } ?? .null
        if let a = server?.entered?.address, let s = ServerReachability.shared.snapshot(a) {
            o["rejected"] = .whole(s.refused)
        }
        // Deprecation header of the server per method and path (old names; the app sends the new ones)
        let stale = StaleCounter.shared.snapshot
        o["deprecation"] = .object(stale.mapValues { e in
            var x: [String: JSONValue] = ["count": .whole(e.count), "header": .text(e.header), "last": .text(ConnectionWatchdog.iso(e.last))]
            if let h = e.hint { x["hint"] = .text(h) }
            return .object(x)
        })
        if let w = playback {
            o["playback"] = ["connecting": .bool(w.isConnecting), "attempts": .whole(w.attempts),
                               "reconnected": .whole(w.reconnected), "gave_up": .whole(w.givenUp),
                               "last_error": w.lastError.map(JSONValue.text) ?? .null,
                               "since": w.since.map { .text(ConnectionWatchdog.iso($0)) } ?? .null]
        }
        // File in motion (503 file_moving, FileMotion.swift)
        o["motion"] = FileMotionDisplay.json(FileMotion.shared.current)
        return .object(o)
    }

    nonisolated static func iso(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: d)
    }

    /// Text of the quiet bar. If permission for the local network is missing (finding iPad 7: freshly installed it said "no
    /// connection to the internet"), it says where to grant it.
    var barText: String {
        if lastError?.hasPrefix(ServerReachability.localNetworkText) == true {
            #if os(iOS)
            return String(localized: "No access to the home network: is Wi-Fi on? Otherwise allow \(Product.name) under Settings › Privacy & Security › Local Network.")
            #elseif os(macOS)
            return String(localized: "No access to the home network: is the network on? Otherwise allow \(Product.name) under System Settings › Privacy & Security › Local Network.")
            #endif
        }
        return String(localized: "Server unreachable, trying again")
    }
}

/// Individual server responses on disk (Caches/Catalog/responses/<server>/<name>.json): detail pages, state per
/// title, Continue Watching, recently added and watchlist. Shown at once, until the server answers; written after every response.
struct ResponseDisk {
    let folder: URL

    init(server: String) {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let s = server.map { $0.isLetter || $0.isNumber ? $0 : "_" }
        folder = base.appending(path: "Catalog").appending(path: "responses").appending(path: String(s))
    }

    /// For the paired server (with profile, like the catalog)
    @MainActor
    static func forValue(_ server: ServerConnection, profile: String? = nil) -> ResponseDisk? {
        guard let a = server.key else { return nil }
        return ResponseDisk(server: a + (profile.map { "#" + $0 } ?? ""))
    }

    private func file(_ name: String) -> URL {
        folder.appending(path: String(name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }) + ".json")
    }

    func readFile<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let d = try? Data(contentsOf: file(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: d)
    }

    func writeFile<T: Encodable>(_ value: T, _ name: String) {
        let target = file(name), folder = folder
        guard let d = try? JSONEncoder().encode(value) else { return }
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? d.write(to: target, options: .atomic)
        }
    }

    func forget(_ name: String) { try? FileManager.default.removeItem(at: file(name)) }

    func delete() {
        try? FileManager.default.removeItem(at: folder)
    }
}

extension ControlError {
    /// Connection to the server failed (not: the server answered, e.g. 404 or 409)
    var isConnectionError: Bool { code == "server_unreachable" }
}

/// "Try Again" after an aborted playback from the server: probe the server first (the library's bar
/// and blocked requests), then open the same title at the last position.
@MainActor
enum PlaybackRetry {
    /// Network or server gone (the engine gave up): one sentence instead of the technical message
    static func text(_ failure: String) -> String? {
        // Still 503 file_moving after 5 min: not a network error, the server is still looking for the file
        if FileInMotion.codes.contains(where: failure.contains) { return String(localized: "The file is still being moved on the server.") }
        // Access withdrawn on the server, or this playback's access ran out: "Try Again" tells which
        if failure.contains("HTTP 401") { return String(localized: "The server no longer allows this device to play. Try again, or ask for a new invitation.") }
        let network = failure.contains("URLError") || failure.contains("NSURLErrorDomain") || failure.contains("HTTP 502")
            || failure.contains("HTTP 503") || failure.contains("HTTP 504")
        return network ? String(localized: "The connection to the server was lost.") : nil
    }

    static func retry(server: ServerConnection, session: AppSession, engine: PlaybackEngine, settings: AppSettings,
                          connection: ConnectionWatchdog) {
        guard let t = session.titleID else { return }
        let d = session.fileID, fromPoint = engine.currentTime
        Task { @MainActor in
            await connection.tryNow()
            LaunchArguments.log("PLAYBACK retry: \(t) from \(TimeFormat.text(fromPoint))")
            do {
                try await LibraryPlayback.startPlaying(title: t, file: d, fromPoint: fromPoint > 1 ? fromPoint : nil, server: server, session: session,
                                                    engine: engine, settings: settings)
            } catch {
                LaunchArguments.log("PLAYBACK retry failed: \(error)")
            }
        }
    }
}

/// Quiet bar over the library while the server is unreachable: not focusable, nothing to do
struct ConnectionBar: View {
    let watchdog: ConnectionWatchdog

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark").accessibilityHidden(true)
            Text(watchdog.barText)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .identifier("connection-bar")
        .allowsHitTesting(false)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

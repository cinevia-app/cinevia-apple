import CineviaProtocol
import Foundation
import Observation
#if os(macOS)
import SystemConfiguration
#endif

/// Link between service and user interface ("API & MCP"): on/off, LAN, port, access grants, pending PIN, certificate.
/// Holds the control API's settings (UserDefaults) and rebuilds the service on changes.
@MainActor @Observable
public final class ControlHub {
    public struct ControlBasics: Sendable {
        public var serviceName: String
        public var productName: String
        public var version: String
        public var bonjourType: String
        /// Prefix of the keychain entries, e.g. the bundle id.
        public var keychain: String
        public var deviceName: String
        /// macos, ios, tvos
        public var platform: String

        public init(serviceName: String, productName: String, version: String, bonjourType: String, keychain: String,
                    deviceName: String, platform: String) {
            self.serviceName = serviceName
            self.productName = productName
            self.version = version
            self.bonjourType = bonjourType
            self.keychain = keychain
            self.deviceName = deviceName
            self.platform = platform
        }
    }

    public private(set) var state = ServiceState()
    public private(set) var pendingPairing: Pairing.Open?
    public private(set) var accessGrants: [AccessGrant] = []
    public private(set) var fingerprint: String?
    /// Debug launch arguments only: nothing in the keychain, settings not saved.
    public private(set) var testMode = false

    public var active: Bool {
        didSet { if active != oldValue, !isSuppressed { remember(); Task { await restart() } } }
    }
    /// LAN with TLS and Bonjour. Default off on macOS, on on iOS/tvOS (there is no loopback from outside there).
    public var lan: Bool {
        didSet { if lan != oldValue, !isSuppressed { remember(); Task { await restart() } } }
    }
    /// Other Cinevia apps may pair as a remote control (role `remote`), also while `active` is off. Default on for iOS and tvOS.
    public var remote: Bool {
        didSet { if remote != oldValue, !isSuppressed { remember(); Task { await restart() } } }
    }
    /// Set by the app as soon as listening makes sense (iOS: after pairing with a server, otherwise the system would ask
    /// for the local network at the very first launch).
    public var remoteReady = false {
        didSet { if remoteReady != oldValue, !active { Task { await restart() } } }
    }
    /// Runs only for remote controls
    var remoteOnly: Bool { !active && remote && remoteReady && !testMode }
    private var wanted: Bool { active || remoteOnly }
    public var port: UInt16 {
        didSet { if port != oldValue, !isSuppressed { remember(); Task { await restart() } } }
    }

    public let basics: ControlBasics
    public let deviceID: String
    /// Pages for `/cockpit/` (see `ControlConfiguration.pages`); set before starting. Default: none.
    @ObservationIgnored public var pages: [String: ControlPage] = [:]
    @ObservationIgnored public private(set) var accessGrantList: AccessGrantList
    @ObservationIgnored public private(set) var pairing: Pairing
    @ObservationIgnored private var tls: TLSIdentity
    @ObservationIgnored private var service: ControlService?
    @ObservationIgnored private let receiver = InvitationReceiver()
    @ObservationIgnored private let app: any AppControl
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isSuppressed = false

    public init(basics: ControlBasics, app: any AppControl, defaults: UserDefaults = .standard) {
        self.basics = basics
        self.app = app
        self.defaults = defaults
        if let id = defaults.string(forKey: "control.device_id") {
            deviceID = id
        } else {
            deviceID = "app-" + Random.hex(4)
            defaults.set(deviceID, forKey: "control.device_id")
        }
        active = defaults.bool(forKey: "control.active")
        lan = defaults.object(forKey: "control.lan") as? Bool ?? (basics.platform != "macos")
        remote = defaults.object(forKey: "control.remote") as? Bool ?? (basics.platform != "macos")
        port = UInt16(exactly: defaults.integer(forKey: "control.port")).flatMap { $0 == 0 ? nil : $0 } ?? ControlConfiguration.defaultLoopbackPort
        let z = AccessGrantList(store: KeychainStore(service: basics.keychain + ".control", account: "access_grants"))
        accessGrantList = z
        pairing = Pairing(accessGrants: z)
        tls = TLSIdentity(store: KeychainStore(service: basics.keychain + ".control", account: "tls"),
                            organization: basics.productName)
        wireUp()
    }

    /// Debug launch arguments: service on at `port` (HTTP 127.0.0.1, HTTPS on port+1 with `lan`), token with role manage
    /// in memory only. Access grants and certificate then live in memory only.
    public func testMode(port: UInt16, token: String?, lan: Bool) async {
        testMode = true
        let z = AccessGrantList(store: InMemoryStore())
        accessGrantList = z
        pairing = Pairing(accessGrants: z)
        tls = TLSIdentity(store: InMemoryStore(), organization: basics.productName)
        wireUp()
        if let token { _ = try? z.new(name: "Startargument", role: .manage, validFor: nil, origin: "start", token: token) }
        accessGrants = z.all
        isSuppressed = true
        self.port = port
        self.lan = lan
        self.active = true
        isSuppressed = false
        await restart()
    }

    private func wireUp() {
        accessGrantList.changed = { [weak self] in Task { @MainActor in self?.accessGrants = self?.accessGrantList.all ?? [] } }
        pairing.changed = { [weak self] o in Task { @MainActor in self?.pendingPairing = o } }
        accessGrants = accessGrantList.all
    }

    private func remember() {
        guard !testMode else { return }
        defaults.set(active, forKey: "control.active")
        defaults.set(lan, forKey: "control.lan")
        defaults.set(remote, forKey: "control.remote")
        defaults.set(Int(port), forKey: "control.port")
    }

    /// Starts the service according to the settings (or stops it). Call again after the app wakes up.
    public func restart() async {
        let before = chain
        let t = Task { @MainActor in
            await before?.value
            await startInternal()
        }
        chain = t
        await t.value
    }

    @ObservationIgnored private var chain: Task<Void, Never>?

    /// After waking up (scenePhase active): restart when the service should run but does not. Waits for a running start
    /// first, so it does not start twice. The new listener announces itself anew on Bonjour.
    public func wakeUp() async {
        await chain?.value
        paused = nil
        // If the start is waiting for a port in use, do not begin again (otherwise a second warning, deadline from scratch)
        if wanted, !state.running, portWaitTask == nil { await restart() }
    }

    /// Background (iOS/tvOS): close listeners cleanly, withdraw the Bonjour entry, discard a pending pairing. The setting
    /// `active` stays; `aufwachen()` starts again.
    public func pauseControl(_ reason: String) async {
        await chain?.value
        portWaitTask?.cancel()
        portWaitTask = nil
        guard service != nil else { return }
        service?.stateChanged = nil
        service?.stop()
        service = nil
        pairing.cancel()
        state = ServiceState()
        paused = reason
        Audit.info("Control API paused: \(reason)")
    }

    /// Why the service is not running right now although it is on (e.g. "background").
    public private(set) var paused: String?

    /// The catalog over the app; the same for the service and the server path.
    public func catalog() -> ControlCatalog {
        ControlCatalog.app(app, accessGrants: accessGrantList, pairing: pairing, info: { [weak self] in
            await self?.info ?? ServiceInfo(version: "", mcp: [], api: [], fingerprint: nil, lan: false, bonjour: nil)
        }, controlSettings: { [weak self] in
            await self?.controlSettings() ?? []
        })
    }

    private func startInternal() async {
        portWaitTask?.cancel()
        portWaitTask = nil
        // The old service no longer reports stopping: the report would arrive after the new one started.
        service?.stateChanged = nil
        service?.stop()
        service = nil
        let remoteOnly = remoteOnly
        guard wanted else {
            state = ServiceState()
            return
        }
        var loaded: TLSIdentity.Loaded?
        if lan || remoteOnly {
            do {
                let n = Self.certificateNames(basics.deviceName)
                loaded = try tls.loadOrCreate(dnsNames: n.dns, ipAddresses: n.ip)
                fingerprint = loaded?.info.fingerprint
            } catch {
                var z = ServiceState()
                z.failure = "\(error)"
                state = z
                Audit.failure("LAN not possible: \(error)")
                // Nothing else to listen on; not "running", so that waking up tries again
                if remoteOnly { return }
            }
        }
        var k = ControlConfiguration(serviceName: basics.serviceName, productName: basics.productName, version: basics.version,
                                    bonjourType: basics.bonjourType, deviceName: basics.deviceName, loopbackPort: remoteOnly ? nil : port,
                                    lanPort: loaded == nil ? nil : (remoteOnly || port == 0 ? 0 : port &+ 1))
        k.remoteOnly = remoteOnly
        k.remoteAllowed = remote
        k.platform = basics.platform
        k.pages = pages
        k.receiver = receiver
        let list = accessGrantList
        let pairing = self.pairing
        let catalog = catalog()
        let d = ControlService(configuration: k, catalog: catalog, accessGrants: list, pairing: pairing, tls: loaded, deviceID: deviceID)
        d.stateChanged = { [weak self, weak d] z in
            Task { @MainActor in
                guard let self, let d, self.service === d else { return }
                self.state = z
            }
        }
        service = d
        do {
            try await d.start()
            state = d.state
        } catch {
            var z = ServiceState()
            z.failure = "\(error)"
            state = z
            if (error as? ControlError)?.code == "port_in_use", port != 0 {
                // If another instance holds the port (old instance still shutting down, Mac app with the same port, second
                // simulator), do not give up: retry every second in the background, up to 10 s (docs/offen.md 1v (6))
                let p = port
                let who = await Self.portOwner(port: p, ownID: deviceID)
                Audit.warningText("Control API: port \(p) in use by \(who); retrying every second, up to 10 s")
                z.failure = "Port \(p) in use by \(who); retrying every second, up to 10 s"
                state = z
                portWaitTask = Task { [weak self] in await self?.waitForPort(d, port: p) }
            }
        }
    }

    /// Retries starting the service `d` while the port is in use (every second, up to 10 s). Runs only while `d` is the
    /// hub's service; a restart (setting, background) cancels it.
    @ObservationIgnored private var portWaitTask: Task<Void, Never>?

    private func waitForPort(_ d: ControlService, port p: UInt16) async {
        let beginning = Date()
        var last: Error?
        for _ in 0..<10 {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, service === d else { return }
            do {
                try await d.start()
                guard service === d else { d.stop(); return }
                state = d.state
                Audit.info("Control API: port \(p) free after \(String(format: "%.1f", Date().timeIntervalSince(beginning))) s, control API running")
                portWaitTask = nil
                return
            } catch {
                last = error
                guard (error as? ControlError)?.code == "port_in_use" else { break }
            }
        }
        guard !Task.isCancelled, service === d else { return }
        let who = await Self.portOwner(port: p, ownID: deviceID)
        let text = (last as? ControlError)?.code == "port_in_use"
            ? "Port \(p) still in use by \(who) after 10 s; the control API is not running (change the port in the settings or quit the other instance)"
            : "The control API does not start: \(last.map { "\($0)" } ?? "?")"
        Audit.failure("Control API: " + text)
        var z = ServiceState()
        z.failure = text
        state = z
        portWaitTask = nil
    }

    /// Who holds the loopback port? Asks `GET /api/v2/health` there (without authentication): a control API of this kind
    /// names version and device id; the same id means an earlier instance of this app (still shutting down), another one
    /// e.g. the Mac app or another simulator on the same Mac.
    nonisolated static func portOwner(port: UInt16, ownID: String) async -> String {
        guard let url = URL(string: "http://127.0.0.1:\(port)/api/v2/health") else { return "?" }
        var r = URLRequest(url: url, timeoutInterval: 1)
        r.cachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: r) else { return "unknown (no answer on /api/v2/health)" }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = (j["device_id"] ?? j["device_id"]) as? String else {
            return "another service (HTTP \(status) on /api/v2/health)"
        }
        let version = j["version"] as? String ?? "?"
        return id == ownID
            ? "an earlier instance of this app (device_id \(id), version \(version))"
            : "another control API (device_id \(id), version \(version); e.g. the Mac app or another simulator)"
    }

    public func stop() {
        portWaitTask?.cancel()
        portWaitTask = nil
        service?.stateChanged = nil
        service?.stop()
        service = nil
        state = ServiceState()
    }

    // MARK: Access grants

    /// New access grant from the app; the token exists only here, once.
    public func generateToken(name: String, role: Role, days: Int?) throws -> String {
        let (_, token) = try accessGrantList.new(name: name, role: role, validFor: days.map { TimeInterval($0) * 86_400 },
                                              origin: testMode ? "start" : "app")
        accessGrants = accessGrantList.all
        return token
    }

    public func revoke(_ id: String) {
        _ = try? accessGrantList.revoke(id)
        accessGrants = accessGrantList.all
    }

    public func setRole(_ id: String, _ role: Role) {
        try? accessGrantList.setRole(id, role)
        accessGrants = accessGrantList.all
    }

    public func usage(_ id: String) -> Usage? { accessGrantList.usage(id) }

    public func cancelPairing() { pairing.cancel() }

    public func renewCertificate() async {
        let n = Self.certificateNames(basics.deviceName)
        _ = try? tls.renew(dnsNames: n.dns, ipAddresses: n.ip)
        await restart()
    }

    // MARK: Display

    public var mcpAddresses: [String] {
        guard !remoteOnly else { return [] }
        var l: [String] = []
        if let p = state.loopbackPort { l.append("http://127.0.0.1:\(p)/mcp") }
        if let p = state.lanPort { l += state.lanAddresses.map { "https://\($0):\(p)/mcp" } }
        return l
    }

    var info: ServiceInfo {
        ServiceInfo(version: basics.version, mcp: mcpAddresses, api: mcpAddresses.map { $0.replacingOccurrences(of: "/mcp", with: "/api/v2") },
                       fingerprint: state.lanPort == nil ? nil : fingerprint.map(SelfSignedCertificate.withColons), lan: state.lanPort != nil,
                       bonjour: state.lanPort == nil ? nil : basics.bonjourType)
    }

    /// Command to copy. For the LAN Claude Code needs to trust the certificate (NODE_EXTRA_CA_CERTS with the PEM from
    /// `certificatePEM`).
    public func claudeCommand(token: String, lanAddress: String? = nil) -> String {
        let url = lanAddress ?? mcpAddresses.first ?? "http://127.0.0.1:\(port)/mcp"
        return "claude mcp add --transport http \(basics.serviceName) \(url) --header \"Authorization: Bearer \(token)\""
    }

    /// Commands for Claude Code, one per address: loopback (only on this device, first on the Mac) and HTTPS per LAN
    /// address, there with the line for the self-signed certificate.
    public func claudeCommands(token: String) -> [String] {
        var addresses = mcpAddresses.isEmpty ? ["http://127.0.0.1:\(port)/mcp"] : mcpAddresses
        #if !os(macOS)
        addresses.sort { $0.hasPrefix("https") && !$1.hasPrefix("https") }
        #endif
        return addresses.map { url in
            let b = "claude mcp add --transport http \(basics.serviceName) \(url) --header \"Authorization: Bearer \(token)\""
            return url.hasPrefix("https") ? b + "\nNODE_EXTRA_CA_CERTS=$HOME/\(basics.serviceName).pem claude" : b
        }
    }

    /// Hint about the certificate for the HTTPS commands.
    public var claudeHint: String? {
        guard state.lanPort != nil, let f = fingerprintDisplay else { return nil }
        return "HTTPS: the certificate is self-signed. Save it under Certificate as \(basics.serviceName).pem and "
            + "compare the fingerprint (SHA-256 \(f), also at /api/v2/health). Without the file "
            + "Claude Code reports DEPTH_ZERO_SELF_SIGNED_CERT."
    }

    public var certificatePEM: String? { tls.info?.pem }
    public var fingerprintDisplay: String? { tls.info?.fingerprintDisplay }

    /// Content for the QR code on tvOS: URL with fingerprint.
    public var pairingURL: String? {
        guard let p = state.lanPort, let ip = state.lanAddresses.first else { return nil }
        return "https://\(ip):\(p)/api/v2/pairing#fp=\(fingerprint ?? "")"
    }

    /// Content of the QR code for "Set Up with iPhone"; nil while the service does not listen on the home network.
    /// Whatever arrives must be confirmed on this screen before anything connects.
    public func receiveInvitation(_ take: @escaping InvitationReceiver.Taker) -> String? {
        guard let p = state.lanPort, let fingerprint else { return nil }
        let a = state.lanAddresses.map { $0.contains(":") ? "[\($0)]:\(p)" : "\($0):\(p)" }.filter(HandOverLink.isHome)
        guard !a.isEmpty else { return nil }
        return HandOverLink(addresses: Array(a.prefix(4)), fingerprint: fingerprint, secret: receiver.start(take)).url
    }

    public func stopReceiving() { receiver.stop() }

    public func controlSettings() -> [Setting] {
        [Setting(name: "control.active", value: .bool(active), type: "boolean", description: "Service on", changeable: false),
         Setting(name: "control.lan", value: .bool(lan), type: "boolean", description: "HTTPS on the LAN with Bonjour", changeable: false),
         Setting(name: "control.port", value: .whole(Int(port)), type: "integer",
                     description: "HTTP on 127.0.0.1; HTTPS on the LAN on port+1", changeable: false)]
    }

    static func certificateNames(_ deviceName: String) -> (dns: [String], ip: [String]) {
        var dns: [String] = []
        // Not ProcessInfo.hostName: it resolves via DNS and blocks (up to minutes).
        #if os(macOS)
        if let n = SCDynamicStoreCopyLocalHostName(nil) as String? { dns.append(n.lowercased() + ".local") }
        #endif
        let bonjour = deviceName.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        dns.append(String(bonjour) + ".local")
        dns.append("localhost")
        return (dns, NetworkInfo.lanAddresses() + ["127.0.0.1", "::1"])
    }
}

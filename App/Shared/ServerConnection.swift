import CineviaProtocol
import CineviaControl
import Foundation
import CineviaEngine
import Network

/// Connection to the library server per protocol/openapi.yaml: discovery (Bonjour `_cinevia._tcp` and the old service name),
/// self-description, pairing by code, search, negotiation. TLS: fingerprint from Bonjour or pinned on first contact
/// (trust on first use), afterwards only this certificate.
@Observable @MainActor
final class ServerConnection {
    struct Registered: Codable, Equatable {
        var address: String
        var name: String
        /// Key fingerprint (SHA-256 of the SPKI, Base64), as the protocol pins; older entries: certificate (hex)
        var fingerprint: String?
        var deviceID: String?
        /// Permissions of the token: from `GET /me` (at launch and after pairing), otherwise per pairing or
        /// `-server-permissions`; nil as long as nothing is known
        var permissions: [String]?
        /// Name of the token on the server (`GET /me`)
        var tokenName: String?
        /// Server ID (`GET /server` `server_id`), stable across restarts and address changes; key for caches and settings
        /// per server (stage A, docs/spike-12-multiple-servers.md). Older entries do not have it yet: then the address
        /// applies until the app learns it (`rememberServerInfo`, key migration).
        var serverID: String?
        /// `host:port` under which the server is reachable from outside; only after an invitation
        var outside: [String]?
        /// `address` is one of those right now
        var away: Bool?
        /// Address at home, to go back to
        var home: String?
        /// Second access for outside: the device was already paired at home and keeps its permissions there. Its token is in
        /// the keychain (account "token.outside.<key>"). nil for a guest: then the only token applies everywhere.
        var outsideDeviceID: String?

        /// The owner has to approve this device first (`InvitationResult.waiting`)
        var waiting: Bool?

        /// Device the server knows this one as, with the access that applies at `address`
        var activeDeviceID: String? { away == true ? outsideDeviceID ?? deviceID : deviceID }
        /// Came with an invitation only, never paired at home
        var isGuest: Bool { outside != nil && outsideDeviceID == nil }

        /// Key for everything stored per server: `server_id`, otherwise the address
        var key: String { serverID ?? address }
    }

    /// Where `entered.permissions` come from
    enum PermissionsSource: String, Sendable {
        /// not asked yet or answer pending
        case unknown
        /// `GET /me`
        case server
        /// Server does not know `/me` (or is unreachable): pairing result, `-server-permissions` or nothing
        case fallback
    }

    /// State of the permissions; the UI shows maintenance buttons only once it is no longer `unknown`
    private(set) var permissionsSource: PermissionsSource = .unknown

    private(set) var found: [ServerEntry] = []
    private(set) var entered: Registered? { didSet { ServerKey.active = entered?.key } }
    private(set) var paired = false
    /// Further paired servers (spike 12, prototype of server choice): parked, each with its token in the keychain
    /// (account "token.<adresse>"). `switchOver` makes one of them the registered one; the library always shows only one.
    private(set) var further: [Registered] = []
    /// Offset per version on the server (Offset.swift): nil unknown, false = route missing; per server address
    var isOffsetOnServer: Bool?
    @ObservationIgnored var offsetChecked: String?
    /// ID of the open pairing request at the server (the UI then shows the code field).
    private(set) var pendingPairing: String?
    /// Expiry of the open pairing request (`valid_until`), for the remaining time below the code field.
    private(set) var pairingValidUntil: Date?
    @ObservationIgnored private var browser: [NWBrowser] = []
    /// Latest results per Bonjour service (`Product.serverBonjourServices`)
    @ObservationIgnored private var resultsPerService: [String: Set<NWBrowser.Result>] = [:]
    /// Bonjour search stalled (usually: local network not allowed); the UI then shows a notice.
    private(set) var searchBlocked: String?
    @ObservationIgnored private var isSearchRestartScheduled = false
    @ObservationIgnored private let tokenStore: any SecretStore
    @ObservationIgnored private let defaults: UserDefaults
    /// Server route (commands from the server); set by the app after launch.
    @ObservationIgnored var method: DevicePath?
    /// The device is in a child profile (set by the app): it stays with its server until the parents leave the profile
    @ObservationIgnored var isChild: (@MainActor () -> Bool)?

    /// Every way to another server passes here (server page, links, invitations, menus, control)
    private func requireAdult() throws {
        guard isChild?() == true else { return }
        throw ControlError("child_profile", "Not in a child profile.", status: 403,
                           display: String(localized: "Only parents can change the server."))
    }

    /// This device's access is gone for good: no token stored. Not when the keychain merely cannot be read right now.
    var isAccessMissing: Bool { entered != nil && !paired && testToken == nil && tokenStore.read() == .missing }

    /// The server no longer knows this device's own access (removed there). The second access for outside says nothing about it.
    func isRevoked(_ e: ControlError) -> Bool {
        e.status == 401 && token != nil && !(entered?.away == true && entered?.outsideDeviceID != nil)
    }

    /// Looks for the paired server at a new address in the home network (same ID, same pinned key)
    @discardableResult
    func findAgain() async -> Bool {
        guard let e = entered, paired, e.fingerprint != nil, let id = e.serverID else { return false }
        restartSearch()
        for _ in 0..<20 {
            if let s = found.first(where: { $0.serverId == id && $0.address != e.address }) {
                return (try? await connectTo(address: s.address, fingerprint: e.fingerprint)) != nil
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }
    /// Test mode (debug only, launch arguments): token in memory only, nothing is stored.
    @ObservationIgnored private var testToken: String?
    /// Connected to the built-in demo catalog (DemoMode.swift); notice in the UI
    private(set) var isDemo = false
    /// Test mode: tokens of the further servers, in memory only
    @ObservationIgnored private var testTokens: [String: String] = [:]
    /// Store of an account ("token", "token.<server_id>" …): the keychain, in unit tests memory
    @ObservationIgnored private let stores: (_ account: String) -> any SecretStore

    init(keychain: String, defaults: UserDefaults = .standard, stores: ((_ account: String) -> any SecretStore)? = nil) {
        self.defaults = defaults
        self.stores = stores ?? { KeychainStore(service: keychain + ".server", account: $0) }
        tokenStore = self.stores("token")
        #if DEBUG || TESTMODE
        // Test mode (-server): do not touch the keychain. A freshly built, ad hoc signed program would otherwise trigger
        // a system prompt for the old token that nobody answers in a test run.
        if ProcessInfo.processInfo.arguments.contains("-server") { return }
        // Simulate first launch (UI test): do not load the stored pairing
        if ProcessInfo.processInfo.arguments.contains("-without-server") { return }
        #endif
        if let d = defaults.data(forKey: "server.registered") { entered = try? JSONDecoder().decode(Registered.self, from: d) }
        switch tokenStore.read() {
        case .found: paired = entered != nil
        // Launched before the device was unlocked: not the same as "no token"
        case .unreadable: isTokenUnread = entered != nil
        case .missing: break
        }
        if let d = defaults.data(forKey: "server.more") { further = (try? JSONDecoder().decode([Registered].self, from: d)) ?? [] }
        ServerKey.active = entered?.key
    }

    /// The keychain was locked at launch: whether the registered server is paired is still open
    private(set) var isTokenUnread = false

    /// App in front: if the token could not be read at launch, now. Returns whether the pairing is back.
    func readTokenAgain() -> Bool {
        guard isTokenUnread, !paired, entered != nil else { return false }
        switch tokenStore.read() {
        case .unreadable: return false
        case .missing:
            isTokenUnread = false
            return false
        case .found:
            isTokenUnread = false
            paired = true
            Audit.app("Token readable again")
            startRoute()
            Task { await loadPermissions() }
            return true
        }
    }

    // MARK: Multiple servers (stage A of server choice, docs/spike-12-multiple-servers.md)

    /// Key of the registered server (`server_id`, otherwise address) for caches and settings
    var key: String? { entered?.key }

    /// All paired servers: the registered one first, then the parked ones
    var pairedEntries: [Registered] {
        (paired ? entered.map { [$0] } ?? [] : []) + further
    }

    /// Parked token: account "token.<server_id>" (or "token.<adresse>" for entries without an ID)
    private func store(_ key: String) -> any SecretStore { stores("token." + key) }

    /// Read a parked token: under the key, otherwise under the address (prototype from session 12)
    private func parkedToken(_ w: Registered) -> String? {
        if testToken != nil { return testTokens[w.key] ?? testTokens[w.address] }
        for k in [w.key, w.address] {
            if case .found(let d) = store(k).read() { return String(decoding: d, as: UTF8.self) }
        }
        return nil
    }

    private func outsideStore(_ key: String) -> any SecretStore { store("outside." + key) }

    private func deleteOutsideToken(_ w: Registered) {
        guard w.outsideDeviceID != nil else { return }
        if testToken != nil { testTokens["outside." + w.key] = nil } else { outsideStore(w.key).delete() }
    }

    private func deleteParkedToken(_ w: Registered) {
        if testToken != nil { testTokens[w.key] = nil; testTokens[w.address] = nil; return }
        store(w.key).delete()
        if w.address != w.key { store(w.address).delete() }
    }

    /// Find a paired server by address or `server_id` (control, elements `server_umschalten:<key>`)
    func pairedEntry(_ identifier: String) -> Registered? {
        let k = identifier.hasSuffix("/") ? String(identifier.dropLast()) : identifier
        return pairedEntries.first { $0.key == k || $0.serverID == k || $0.address == k }
    }

    private static var storageError: ControlError {
        ControlError("storage_error", "Token could not be stored in the keychain.", status: 500,
                     display: String(localized: "The access to the server could not be saved on this device. Please try again."))
    }

    /// Copies the token of the registered server to where it waits while another one is registered. Before that nothing may
    /// replace or delete it: without its token the pairing is lost. Returns false if there is no token (any more).
    @discardableResult
    private func keepToken() throws -> Bool {
        guard let e = entered, paired || isTokenUnread else { return false }
        if let testToken {
            testTokens[e.key] = testToken
            return true
        }
        switch tokenStore.read() {
        case .found(let d):
            guard store(e.key).write(d) else { throw Self.storageError }
            return true
        case .missing: return false
        case .unreadable: throw Self.storageError
        }
    }

    /// The registered server stays after all: no second copy of its token
    private func dropCopy() {
        guard let e = entered, !further.contains(where: { $0.key == e.key }) else { return }
        deleteParkedToken(e)
    }

    /// Move the registered, paired server with its token to the further ones and put `token` in its place (switching to another
    /// one). If the keychain refuses, nothing has changed.
    private func park(for token: String) throws {
        let kept = try keepToken()
        if testToken != nil {
            testToken = token
        } else if !tokenStore.write(Data(token.utf8)) {
            if kept { dropCopy() }
            throw Self.storageError
        }
        if kept { listParked() }
    }

    private func listParked() {
        guard let e = entered else { return }
        further.removeAll { $0.key == e.key || $0.address == e.address }
        further.append(e)
        rememberOthers()
        Audit.app("Server parked: \(e.name) \(e.address)")
    }

    private func rememberOthers() {
        guard testToken == nil else { return }
        defaults.set(try? JSONEncoder().encode(further), forKey: "server.more")
    }

    /// Switch to a further paired server (address or `server_id`): the previous one is parked (stays paired), the chosen
    /// one registered. Also works if the chosen one is unreachable right now (then the bar shows it); the app clears and
    /// reloads the library (`AppUI.serverChanged`).
    func switchOver(address raw: String) throws -> Registered {
        let identifier = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        if let e = entered, paired, e.address == identifier || e.serverID == identifier { return e }
        guard let target = further.first(where: { $0.address == identifier || $0.serverID == identifier }) else {
            throw ControlError("not_found", "No further paired server with this address or ID.", status: 404)
        }
        try requireAdult()
        guard let newToken = parkedToken(target) else {
            throw ControlError("storage_error", "No token for this server in the keychain; pair again.", status: 409)
        }
        try park(for: newToken)
        method?.stop()
        further.removeAll { $0.key == target.key }
        deleteParkedToken(target)
        entered = target
        paired = true
        forgetMe()
        permissionsSource = .unknown
        isOffsetOnServer = nil
        offsetChecked = nil
        pendingPairing = nil
        pairingValidUntil = nil
        remember()
        rememberOthers()
        Audit.app("Server switched: \(target.name) \(target.address)")
        startRoute()
        Task { await loadPermissions() }
        return target
    }

    /// Forget a further (parked) server
    func forget(address: String) {
        guard let w = further.first(where: { $0.address == address || $0.serverID == address }) else { return }
        further.removeAll { $0.key == w.key }
        deleteParkedToken(w)
        deleteOutsideToken(w)
        rememberOthers()
    }

    /// Remember `server_id` and name from the self-description (registered or parked server with this address). When the
    /// app learns the ID for the first time, caches, profile, pending progress and parked token move from the address to
    /// the ID (server key migration); a new IP loses nothing afterwards.
    func rememberServerInfo(_ a: ServerDetails, address: String) {
        let id = a.serverId
        guard !id.isEmpty else { return }
        if var e = entered, e.address == address {
            guard e.serverID != id else { return }
            let old = e.key
            e.serverID = id
            entered = e
            remember()
            if old != id, paired { ServerKey.migrate(from: old, after: id) }
            Audit.app("Server ID remembered: \(e.name) \(id)")
        } else if let i = further.firstIndex(where: { $0.address == address }), further[i].serverID != id {
            let old = further[i]
            further[i].serverID = id
            if testToken != nil {
                if let t = testTokens[old.key] { testTokens[id] = t; testTokens[old.key] = nil }
            } else if let t = parkedToken(old), store(id).write(Data(t.utf8)) {
                store(old.key).delete()
            }
            rememberOthers()
            ServerKey.migrate(from: old.key, after: id)
        }
    }

    /// Backfill the ID of the registered server (older entries): one `GET /server` without token
    func backfillID() async {
        guard let e = entered, e.serverID == nil else { return }
        let c = LibraryClient(address: e.address, fingerprint: e.fingerprint, check: true)
        guard let a = try? await c.sendMessage("GET", "/server", deadline: 10),
              let info = try? JSONDecoder().decode(ServerDetails.self, from: a.data) else { return }
        rememberServerInfo(info, address: e.address)
        if let k = key { ConnectionWatchdog.rememberCapability(info, key: k) }
    }

    /// What `removeItem` would do (preview for screen and control `preview_server_removal`): name, whether it is the registered
    /// one, pending progress, where the library switches to afterwards
    struct RemovalPreview {
        var server: Registered
        var active: Bool
        var following: Registered?
        var pending: Int
    }

    func removalPreview(_ identifier: String, pending: Int) throws -> RemovalPreview {
        guard let e = pairedEntry(identifier) else {
            throw ControlError("not_found", "No paired server with this address or ID.", status: 404)
        }
        let active = e.key == entered?.key
        return RemovalPreview(server: e, active: active, following: active ? further.first : nil, pending: pending)
    }

    /// Remove a paired server (only after confirmation on the screen): token gone, caches and settings of this server
    /// gone. If it was the registered one, the first further one becomes registered (result); otherwise the app stays
    /// without a server. On the server itself the device stays registered (signing out happens there).
    @discardableResult
    func removeItem(_ identifier: String) throws -> Registered? {
        try requireAdult()
        guard let e = pairedEntry(identifier) else {
            throw ControlError("not_found", "No paired server with this address or ID.", status: 404)
        }
        var new: Registered?
        if e.key == entered?.key {
            if let w = further.first, parkedToken(w) != nil {
                // Switch first (parks the one to remove), then forget the parked one
                new = try switchOver(address: w.serverID ?? w.address)
                forget(address: e.address)
            } else {
                disconnect()
            }
        } else {
            forget(address: e.address)
        }
        ServerKey.delete(e.key, address: e.address)
        Audit.app("Server removed: \(e.name) \(e.address)")
        return new
    }

    #if DEBUG || TESTMODE
    /// Test mode: add a second paired server with its token in memory (`-server2`, `-server2-token`)
    func addTestModeServer(address raw: String, token t: String) async {
        let address = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        var name = defaults.string(forKey: "test_mode.name." + address) ?? address
        var id = defaults.string(forKey: "test_mode.id." + address)
        if let a = try? await LibraryClient(address: address, fingerprint: nil, check: true).sendMessage("GET", "/server"),
           let info = try? JSONDecoder().decode(ServerDetails.self, from: a.data) {
            name = info.name
            id = info.serverId
            defaults.set(name, forKey: "test_mode.name." + address)
            defaults.set(id, forKey: "test_mode.id." + address)
        }
        var w = Registered(address: address, name: name, fingerprint: nil, deviceID: nil)
        w.serverID = id
        testTokens[w.key] = t
        further.removeAll { $0.address == address }
        further.append(w)
    }
    #endif

    // MARK: Discovery

    func startSearch() {
        guard browser.isEmpty else { return }
        for service in Product.serverBonjourServices {
            let b = NWBrowser(for: .bonjourWithTXTRecord(type: service, domain: nil), using: .tcp)
            b.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.resultsPerService[service] = results
                    await self.adopt(self.resultsPerService.values.flatMap { $0 })
                }
            }
            // Before the "Local Network" permission (macOS 15+, iOS 14+) the browser gets stuck in .waiting(PolicyDenied)
            // and does not always recover by itself after allowing it: then restart (finding Mac 15.12.).
            b.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in self?.browserState(state, service: service) }
            }
            b.start(queue: .main)
            browser.append(b)
        }
    }

    private func browserState(_ state: NWBrowser.State, service: String) {
        switch state {
        case .ready:
            searchBlocked = nil
        case .waiting(let failure), .failed(let failure):
            searchBlocked = "\(service): \(failure)"
            restartSearch(after: .seconds(3))
        default:
            break
        }
    }

    /// Discard and recreate all browsers, e.g. when the app is in front again (permission possibly granted meanwhile).
    func restartSearch(after pause: Duration = .zero) {
        guard !isSearchRestartScheduled else { return }
        isSearchRestartScheduled = true
        Task { @MainActor in
            if pause > .zero { try? await Task.sleep(for: pause) }
            isSearchRestartScheduled = false
            let old = browser
            browser = []
            old.forEach { $0.cancel() }
            startSearch()
        }
    }

    /// Results of all services; a server answering under both services appears once (server_id, otherwise address).
    private func adopt(_ results: [NWBrowser.Result]) async {
        var list: [ServerEntry] = []
        for e in results {
            guard case .service(let name, _, _, _) = e.endpoint else { continue }
            var fp: String?, id: String?
            if case .bonjour(let txt) = e.metadata {
                fp = txt["key_fingerprint"] ?? txt["fingerprint"]
                // Server from 753438e: server_id in the TXT record (stable across address changes); recognizes paired servers without a connection
                id = txt["server_id"].flatMap { $0.isEmpty ? nil : $0 }
            }
            guard let hostPort = await Self.resolve(e.endpoint) else { continue }
            let address = "https://\(hostPort)"
            let isRegistered = entered.map { $0.address == address || (id != nil && $0.serverID == id) } ?? false
            list.append(ServerEntry(name: name, address: address, origin: "bonjour", fingerprint: fp,
                                       connected: isRegistered, paired: paired && isRegistered, serverId: id,
                                       key: id ?? address))
        }
        var ids = Set<String>(), addresses = Set<String>()
        list = list.filter { e in
            let s = e.key ?? e.address
            let new = !ids.contains(s) && !addresses.contains(e.address)
            ids.insert(s); addresses.insert(e.address)
            return new
        }
        found = list.sorted { $0.name < $1.name }
    }

    /// Bonjour service to host:port (connect briefly, read the remote endpoint).
    nonisolated static func resolve(_ e: NWEndpoint) async -> String? {
        let c = NWConnection(to: e, using: .tcp)
        let once = OnceFlag()
        return await withCheckedContinuation { k in
            c.stateUpdateHandler = { z in
                switch z {
                case .ready:
                    var s: String?
                    // IPv4 without "%en0" (otherwise the URL is invalid), IPv6 with zone as %25
                    if case .hostPort(let h, let p) = c.currentPath?.remoteEndpoint { s = BonjourAddress.hostPort(h, p) }
                    if once.once() { k.resume(returning: s) }
                    c.cancel()
                case .failed, .cancelled:
                    if once.once() { k.resume(returning: nil) }
                default: break
                }
            }
            c.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if once.once() { k.resume(returning: nil) }
                c.cancel()
            }
        }
    }

    var list: [ServerEntry] {
        // Same server_id as a paired server: its address (otherwise two entries, finding run AQ, offen.md 2a);
        // connected/paired recomputed here, because `found` may date from before pairing
        let known = ([entered].compactMap { $0 } + further).map { (serverId: $0.serverID, address: $0.address) }
        var l = BonjourAddress.match(found, known: known).map { e -> ServerEntry in
            var x = e
            if x.address == entered?.address {
                x.deviceId = entered?.deviceID; x.serverRoute = method?.status.text
                x.connected = true; x.paired = paired
            }
            return x
        }
        if let e = entered, !l.contains(where: { $0.address == e.address }) {
            l.insert(ServerEntry(name: e.name, address: e.address, origin: "registered", fingerprint: e.fingerprint,
                                   connected: true, paired: paired, deviceId: e.deviceID, serverRoute: method?.status.text), at: 0)
        }
        for w in further {
            if let i = l.firstIndex(where: { $0.address == w.address }) {
                l[i].paired = true
                l[i].origin = "another"
                l[i].deviceId = w.deviceID
            } else {
                l.append(ServerEntry(name: w.name, address: w.address, origin: "another", fingerprint: w.fingerprint,
                                       connected: false, paired: true, deviceId: w.deviceID))
            }
        }
        // ID and key of the paired ones (registered and parked)
        for e in ([entered].compactMap { $0 } + further) {
            if let i = l.firstIndex(where: { $0.address == e.address }) {
                l[i].serverId = e.serverID
                if l[i].paired { l[i].key = e.key }
            }
        }
        return l
    }

    // MARK: Server route

    /// Device access for the server route, if paired.
    var account: DevicePath.Account? {
        guard let e = entered, paired, let id = e.activeDeviceID, let token else { return nil }
        return DevicePath.Account(address: e.address, fingerprint: e.fingerprint, token: token, deviceID: id)
    }

    /// Connects the server route if an account exists (launch, after pairing, foreground).
    func startRoute() {
        guard let method, let k = account else { return }
        method.start(k)
    }

    var client: LibraryClient? {
        entered.map { LibraryClient(address: $0.address, fingerprint: $0.fingerprint, token: paired ? token : nil) }
    }

    // MARK: Connect, pair

    func connectTo(address raw: String, fingerprint: String?) async throws -> ServerEntry {
        let address = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        let fp = fingerprint ?? found.first { $0.address == address }?.fingerprint
            ?? (entered?.address == address ? entered?.fingerprint : nil)
            ?? further.first { $0.address == address }?.fingerprint
        let response = try await LibraryClient(address: address, fingerprint: fp, check: true).sendMessage("GET", "/server")
        let info = try JSONDecoder().decode(ServerDetails.self, from: response.data)
        try ServerID.require(info.serverId)
        // The same server at a new address is fine for a child as well, the key is checked below
        if !(paired && entered?.serverID == info.serverId && (entered?.fingerprint != nil || entered?.address == address)) { try requireAdult() }
        // Already paired (parked, same ID or address): switch instead of pairing again; the entry takes over a new
        // address of the same server (same `server_id`, same key)
        if let i = further.firstIndex(where: { $0.serverID == info.serverId || $0.address == address }) {
            try response.requirePin(further[i].fingerprint)
            further[i].address = address
            if further[i].outside != nil { further[i].home = address; further[i].away = false }
            further[i].name = info.name
            further[i].serverID = info.serverId
            rememberOthers()
            _ = try switchOver(address: info.serverId)
            Audit.app("Server chosen (already paired): \(info.name) \(address)")
            return list.first { $0.address == address }!
        }
        // The key is pinned (survives certificate renewal). If the server reports a different one than the one it
        // speaks with, something is wrong.
        if let reported = info.keyFingerprint, let watched = response.seenKey,
           !KeyFingerprint.equal(reported, watched) {
            throw ControlError("fingerprint", "The server reports a different key than it uses.", status: 409)
        }
        let pin = fp.flatMap { KeyFingerprint.isKey($0) ? $0 : nil } ?? response.seenKey ?? fp ?? response.watched
        var new = Registered(address: address, name: info.name, fingerprint: pin, deviceID: nil)
        new.serverID = info.serverId
        if entered?.serverID == info.serverId, entered?.address != address, paired {
            // The same paired server under a new address: update the address, pairing stays. The ID alone proves nothing: from
            // now on the token goes there, so it must be the pinned key, and never plain http
            try response.requirePin(entered?.fingerprint)
            entered?.address = address
            entered?.name = info.name
            if entered?.outside != nil { entered?.home = address; entered?.away = false }
            remember()
            Audit.app("Server address updated: \(info.name) \(address)")
            startRoute()
            return list.first { $0.address == address }!
        }
        if new.address != entered?.address {
            // The previous one stays as a further paired server (switch), instead of deleting its token
            if try keepToken() { listParked() }
            method?.stop()
            further.removeAll { $0.address == address }
            rememberOthers()
            tokenStore.delete()
            paired = false
            isTokenUnread = false
            entered = new
        } else {
            if paired { try response.requirePin(entered?.fingerprint) }
            entered?.name = new.name
            entered?.fingerprint = new.fingerprint
            remember()
            rememberServerInfo(info, address: address)
        }
        remember()
        Audit.app("Server registered: \(info.name) \(address)")
        return list.first { $0.address == address }!
    }

    /// The open request no longer applies (expired, discarded, server restarted): UI shows "Request New Code"
    func forgetPairing() {
        pendingPairing = nil
        pairingValidUntil = nil
    }

    func pair(code: String?, device: Device) async throws -> JSONValue {
        guard let e = entered else { throw ControlError("no_server", "Call server_connect first.") }
        let c = LibraryClient(address: e.address, fingerprint: e.fingerprint)
        if let code {
            guard let id = pendingPairing else { throw ControlError("invalid_request", "Request without code first.", status: 409) }
            let r = try await c.confirmPairing(id, code: code)
            guard tokenStore.write(Data(r.token.utf8)) else { throw ControlError("storage_error", "Token could not be stored in the keychain.", status: 500) }
            // Paired anew: an access for outside belonged to the previous device
            deleteOutsideToken(e)
            entered?.outside = nil
            entered?.outsideDeviceID = nil
            entered?.home = nil
            entered?.away = nil
            entered?.waiting = nil
            entered?.deviceID = r.deviceId
            entered?.permissions = r.permissions.map(\.rawValue)
            paired = true
            pendingPairing = nil
            pairingValidUntil = nil
            remember()
            Audit.app("Paired with server: \(e.name) as \(r.deviceId), permissions \(r.permissions.map(\.rawValue).joined(separator: ","))")
            startRoute()
            permissionsSource = .unknown
            Task { await loadPermissions() }
            return ["status": "paired", "device_id": .text(r.deviceId), "permissions": .list(r.permissions.map { .text($0.rawValue) })]
        }
        // The request registers the device with its capabilities; the server creates it on confirmation.
        let a = PairingRequest(deviceName: device.name, deviceKind: device.kind, platform: device.platform,
                               client: Program(name: Product.name, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"),
                               capabilities: device.capabilities)
        let (v, _) = try await c.requestPairing(a)
        pendingPairing = v.id
        pairingValidUntil = Self.timestamp(v.validUntil)
        return ["status": .text(v.status.rawValue), "id": .text(v.id), "valid_until": .text(v.validUntil),
                "hint": "The server now shows a code; call server_pair with code."]
    }

    /// `GET /me`, shared: a running query is awaited, an answer is valid for 5 s (permissions and profiles both ask at
    /// launch)
    func me() async throws -> Me {
        if let t = meTask {
            let run = meRun
            let i = try await t.value
            guard run == meRun else { throw CancellationError() }
            return i
        }
        if let (i, scheduled_at) = meLast, Date().timeIntervalSince(scheduled_at) < 5 { return i }
        guard let c = client else { throw ControlError("no_server", "No paired server.") }
        let t = Task { @MainActor in try await c.json(Me.self, "GET", "/me") }
        meTask = t
        let run = meRun
        defer { if run == meRun { meTask = nil } }
        let i = try await t.value
        // Another server or token since then: this answer is about the previous one
        guard run == meRun else { throw CancellationError() }
        meLast = (i, Date())
        return i
    }
    func forgetMe() {
        meRun += 1
        meTask?.cancel()
        meTask = nil
        meLast = nil
    }
    @ObservationIgnored private var meRun = 0
    @ObservationIgnored private var meTask: Task<Me, Error>?
    @ObservationIgnored private var meLast: (Me, Date)?

    /// `GET /me`: name and permissions of the own token. Replaces what pairing or `-server-permissions` said; if the server
    /// does not know the endpoint (older version) or does not answer, those remain as fallback.
    @discardableResult
    func loadPermissions() async -> PermissionsSource {
        guard paired, let c = client else { return permissionsSource }
        do {
            let me = try await me()
            entered?.permissions = me.permissions.map(\.rawValue)
            entered?.waiting = nil
            entered?.tokenName = me.name
            if let g = me.deviceId, entered?.deviceID == nil, entered?.away != true { entered?.deviceID = g }
            remember()
            permissionsSource = .server
            await adoptAway(me)
        } catch is CancellationError {
            // Switched meanwhile: the new entry asks for itself
        } catch {
            permissionsSource = .fallback
        }
        return permissionsSource
    }

    /// Demo mode: connect to the in-process sample server (DemoMode.swift), in memory only like test mode.
    /// Disconnecting ends the demo; after a restart the app is without a server again.
    func demo(address: String, token: String) async throws {
        try requireAdult()
        _ = try await testMode(address: address, token: token, pin: nil)
        isDemo = true
    }

    /// Server with a ready-made token (`-server`, `-server-token` in test mode; demo mode), in memory only; keychain and
    /// stored entry stay untouched. Without `pin` the first key seen applies.
    /// From test mode (launch arguments) only reachable in debug/release test (`token create` on the server).
    func testMode(address raw: String, token t: String, pin: String?, permissions: [String]? = nil) async throws -> ServerDetails {
        let address = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        let response: LibraryClient.Response
        do {
            response = try await LibraryClient(address: address, fingerprint: pin, check: true).sendMessage("GET", "/server")
        } catch let f as ControlError where f.isConnectionError {
            // Server gone at launch (cold start without server, ConnectionTests): continue like a paired device with the
            // last state; the ConnectionWatchdog probes
            testToken = t
            entered = Registered(address: address, name: defaults.string(forKey: "test_mode.name." + address) ?? address,
                                      fingerprint: pin, deviceID: nil, permissions: permissions,
                                      serverID: defaults.string(forKey: "test_mode.id." + address))
            paired = true
            permissionsSource = .unknown
            ServerReachability.shared.reportAgain(address)
            throw f
        }
        let info = try JSONDecoder().decode(ServerDetails.self, from: response.data)
        ConnectionWatchdog.rememberCapability(info, key: info.serverId)
        defaults.set(info.name, forKey: "test_mode.name." + address)
        defaults.set(info.serverId, forKey: "test_mode.id." + address)
        testToken = t
        entered = Registered(address: address, name: info.name, fingerprint: pin ?? response.seenKey, deviceID: nil,
                                  permissions: permissions, serverID: info.serverId)
        paired = true
        permissionsSource = .unknown
        return info
    }

    func disconnect() {
        forgetMe()
        if testToken != nil {
            testToken = nil
            isDemo = false
            entered = nil
            paired = false
            return
        }
        method?.stop()
        if let e = entered { deleteOutsideToken(e) }
        tokenStore.delete()
        entered = nil
        paired = false
        remember()
    }

    nonisolated static func timestamp(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s)
    }

    /// The server denied a permission (403): remember it for the UI
    func rememberPermissions(without permission: String) {
        guard var e = entered else { return }
        if permissionsSource == .unknown { permissionsSource = .fallback }
        // Read first, then write: `entered?.permissions = (entered?.permissions …)` reads during the write access
        // (exclusivity conflict, crash on 403 for PATCH /settings in the completeness run)
        e.permissions = (e.permissions ?? ["read", "play", "control", "maintain"]).filter { $0 != permission }
        entered = e
        remember()
    }

    private func remember() {
        guard testToken == nil else { return }
        defaults.set(entered.flatMap { try? JSONEncoder().encode($0) }, forKey: "server.registered")
    }

    /// Token that applies at the current address
    var token: String? {
        if let e = entered, e.away == true, e.outsideDeviceID != nil {
            if testToken != nil { return testTokens["outside." + e.key] }
            if case .found(let d) = outsideStore(e.key).read() { return String(decoding: d, as: UTF8.self) }
            return nil
        }
        return mainToken
    }

    private var mainToken: String? {
        if let testToken { return testToken }
        if case .found(let d) = tokenStore.read() { return String(decoding: d, as: UTF8.self) }
        return nil
    }

    // MARK: From outside (invitation)

    /// Redeems an invitation. An unknown server becomes the registered one (the previous one is parked); a server that is
    /// already paired at home keeps that access and gets a second one for outside.
    /// Returns whether the owner has to approve the device first.
    @discardableResult
    func redeem(_ input: InvitationInput) async throws -> Bool {
        try requireAdult()
        // An invitation works once: first make sure that the previous server can be kept
        try keepToken()
        defer { dropCopy() }
        let r = try await InvitationClient.redeem(input, device: ServerDiscoveryView.device)
        let id = r.result.serverId
        let outside = r.result.addresses.isEmpty ? input.addresses : r.result.addresses
        if isDemo { disconnect() }
        if let known = pairedEntry(id) {
            // The same ID with another key is another server
            if let pin = known.fingerprint, KeyFingerprint.isKey(pin), !KeyFingerprint.equal(pin, r.fingerprint) {
                throw ControlError("fingerprint", "The server uses a different key than when pairing.", status: 409)
            }
            if entered?.key != known.key { _ = try switchOver(address: known.key) }
            guard var e = entered else { return false }
            let data = Data(r.result.token.utf8)
            let written: Bool
            if e.isGuest {
                if testToken != nil { testToken = r.result.token; written = true } else { written = tokenStore.write(data) }
                e.deviceID = r.result.deviceId
                e.waiting = r.result.waiting
            } else {
                if testToken != nil { testTokens["outside." + e.key] = r.result.token; written = true } else { written = outsideStore(e.key).write(data) }
                e.outsideDeviceID = r.result.deviceId
                if e.home == nil { e.home = e.address }
            }
            guard written else { throw ControlError("storage_error", "Token could not be stored in the keychain.", status: 500) }
            e.outside = outside
            entered = e
            remember()
            accessChanged()
        } else {
            try park(for: r.result.token)
            method?.stop()
            var new = Registered(address: r.address, name: r.result.serverName, fingerprint: r.fingerprint, deviceID: r.result.deviceId,
                                 permissions: r.result.permissions.map(\.rawValue), serverID: id)
            new.outside = outside
            new.away = true
            new.waiting = r.result.waiting
            entered = new
            paired = true
            isDemo = false
            forgetPairing()
            remember()
            accessChanged()
        }
        Audit.app("Invitation redeemed: \(r.result.serverName) as \(r.result.deviceId)")
        return r.result.waiting == true
    }

    /// A device paired at home that the owner released for it fetches its access for outside by itself, and gives it up when the
    /// release is gone. An access that came with an invitation stays untouched.
    private func adoptAway(_ me: Me) async {
        guard let e = entered, e.away != true, !e.isGuest, let own = e.deviceID, own == me.deviceId,
              e.outsideDeviceID == nil || e.outsideDeviceID == own else { return }
        let run = meRun
        guard let offer = me.away, !offer.addresses.isEmpty else {
            guard e.outsideDeviceID == own else { return }
            deleteOutsideToken(e)
            entered?.outside = nil
            entered?.outsideDeviceID = nil
            entered?.home = nil
            return remember()
        }
        var addresses = offer.addresses
        if !offer.active || e.outsideDeviceID == nil || !hasOutsideToken(e) {
            // The old one counts no longer; if the answer gets lost, it must not look as if everything were in place
            deleteOutsideToken(e)
            guard let c = client, let pass = try? await c.json(AwayPass.self, "POST", "/me/away"), pass.deviceId == own,
                  run == meRun, entered?.key == e.key, entered?.away != true else { return }
            if testToken != nil { testTokens["outside." + e.key] = pass.token } else {
                guard outsideStore(e.key).write(Data(pass.token.utf8)) else { return }
            }
            addresses = pass.addresses
            Audit.app("Access from outside fetched: \(e.name)")
        }
        entered?.outsideDeviceID = own
        entered?.outside = addresses
        if entered?.home == nil { entered?.home = e.address }
        remember()
    }

    private func hasOutsideToken(_ e: Registered) -> Bool {
        if testToken != nil { return testTokens["outside." + e.key] != nil }
        if case .found = outsideStore(e.key).read() { return true }
        return false
    }

    // MARK: Inviting others

    /// "Invite Someone": the owner allowed it for this device, and it is at home
    var canInvite: Bool {
        guard paired, !isDemo, let e = entered, e.away != true, permissionsSource == .server, let r = e.permissions else { return false }
        return r.contains("invite") || r.contains("manage")
    }

    func invite(_ name: String) async throws -> NewInvitation {
        guard let c = client else { throw ControlError("no_server", "No paired server.", status: 409) }
        return try await c.json(NewInvitation.self, "POST", "/invitations", body: InvitationCreation(name: name, validDays: 1))
    }

    func withdraw(_ i: Invitation) async throws {
        _ = try await client?.sendMessage("DELETE", "/invitations/" + Self.pathComponent(i.id))
    }

    enum Approval { case waiting, given, refused }

    /// Asks whether the owner has approved this device meanwhile; nil without an answer
    func checkApproval() async -> Approval? {
        forgetMe()
        do {
            _ = try await me()
            await loadPermissions()
            return .given
        } catch let e as ControlError {
            if e.status == 401 { return .refused }
            return e.code == "approval_pending" || e.serverMessage?.code == "approval_pending" ? .waiting : nil
        } catch { return nil }
    }

    /// Token, permissions or address changed: whatever was asked with the old ones no longer counts.
    private func accessChanged() {
        forgetMe()
        permissionsSource = .unknown
        isOffsetOnServer = nil
        offsetChecked = nil
        startRoute()
        Task { await loadPermissions() }
    }

    /// Requests at launch wait for the first `chooseAddress` (only with an invitation does it take time); what is stored is
    /// on screen meanwhile.
    func settleAddress() {
        guard settling == nil else { return }
        settling = Task { await chooseAddress() }
    }
    func addressSettled() async { if let s = settling { _ = await s.value } }
    @ObservationIgnored private var settling: Task<Bool, Never>?

    /// Finds out where the server answers right now: at home if possible, otherwise from outside. Only the pinned key counts.
    /// Returns whether the address changed. Does nothing without an invitation.
    @discardableResult
    func chooseAddress() async -> Bool {
        guard let e = entered, paired, let pin = e.fingerprint, let outside = e.outside, !outside.isEmpty else { return false }
        let near = [e.home, e.away == true ? nil : e.address, found.first { $0.serverId != nil && $0.serverId == e.serverID }?.address].compactMap { $0 }
        var target = await AwayAddress.first(near, fingerprint: pin, deadline: 2)
        let isHome = target != nil
        if target == nil {
            var far = await AwayAddress.resolve(all: outside)
            // The one in use first: nothing changes as long as it answers
            if let i = far.firstIndex(of: e.address) { far.swapAt(0, i) }
            target = await AwayAddress.first(far, fingerprint: pin, deadline: 8)
        }
        guard let target, target != e.address, entered?.key == e.key, entered?.address == e.address else { return false }
        method?.stop()
        entered?.address = target
        entered?.away = !isHome
        if isHome { entered?.home = target }
        remember()
        Audit.app("Server reached \(isHome ? "at home" : "from outside"): \(e.name)")
        accessChanged()
        return true
    }

    // MARK: Catalog

    func search(_ text: String, limit: Int) async throws -> [Hit] {
        guard paired, let c = client else { return [] }
        let query = [URLQueryItem(name: "limit", value: String(min(limit, 100)))] + (text.isEmpty ? [] : [URLQueryItem(name: "search", value: text)])
        let s = try await c.json(SearchResult.self, "GET", "/titles", query: query)
        // Server order (quality), plus what it matched on (`match_reason`) as on the tile
        return s.items.map {
            var t = Hit(kind: "title", name: $0.title, titleId: $0.id, year: $0.year)
            t.matchReason = $0.matchReason?.rawValue
            t.originalTitle = $0.originalTitle
            t.series = $0.series.map { "\($0.title) \(Series.short($0))" }
            t.hint = MatchHint.text($0)
            return t
        }
    }

    /// Target for the engine: URL, headers (token) and a URLSession with a pinned key.
    struct PlaybackTarget {
        var url: URL
        var header: [String: String]
        var session: URLSession?
        var fileID: String?
        /// How the version was chosen (negotiation or fallback), for log and diagnostics
        var choice: String = ""
        /// Blu-ray disc image: main playlist per catalog (`tech.playlist`), otherwise the engine chooses
        var playlist: String?
        /// Storage location the server delivers from (offer `location_id` or `?location=`); nil = server chooses
        var location: String?
        /// Display size per server (`tech.video.display_*`) if it differs from the pixel size: the engine uses it as
        /// aspect ratio when the stream carries none (DVD disc image without PAR)
        var display: (width: Int, height: Int)?
        /// Subtitles of the chosen offer (`Offer.subtitles`); including the subtitle files (path `webvtt`/`file`)
        var subtitles: [Offer.Subtitle]?
        /// UHD disc image also as HLS from the server (`HLSDiscImage`): the engine then plays via AVPlayer, `url` is the fallback
        var hls: URL?
        /// Companion audio (task Engine 54): audio tracks of the version from an audio file of the server (`audio[].file_id`, `url`)
        var companionAudio: [CompanionAudioTrack] = []
    }

    /// Display size of a version, only if it differs from the pixel size (otherwise there is nothing to add)
    static func display(_ d: File?) -> (width: Int, height: Int)? {
        guard let v = d?.tech.video, let fromPoint = v.displayWidth, let ah = v.displayHeight, fromPoint > 0, ah > 0,
              fromPoint != v.width || ah != v.height else { return nil }
        return (fromPoint, ah)
    }

    /// Asks the server for the matching version (`VersionSelection`: range, requested file, with smoothing a 60p version
    /// first). If the server does not know `/playback/negotiate` (404 on the path), it goes directly via
    /// `/files/{id}/stream` of the requested or first version.
    func playbackAddress(title: String, file: String?, device: Device, languages: [String],
                        smoothing: Bool = false) async throws -> PlaybackTarget {
        guard let e = entered, paired, let c = client, let f = device.capabilities else {
            throw ControlError("no_server", "No paired server; call server_connect and server_pair first.")
        }
        // Languages in ISO 639-2/B like the server's tracks (setting "deu" -> "ger", "fra" -> "fre", "de" -> "ger")
        var b: [String] = []
        for s in languages.compactMap(LanguageCode.normalize) where !b.contains(s) { b.append(s) }
        let a = NegotiateRequest(titleId: title, deviceId: e.activeDeviceID, capabilities: f, languages: b.isEmpty ? nil : b)
        let response: NegotiateResponse
        do {
            // DTS only limited (own core decoder): `capabilities.audio_eingeschraenkt`, so that the server prefers the
            // companion audio (task Engine 54, item 1; additive, older servers ignore the field)
            response = try await c.json(NegotiateResponse.self, "POST", "/playback/negotiate", body: CompanionAudio.request(a))
        } catch let failure as ControlError where failure.status == 404 && failure.code == "not_found"
                                            && (failure.serverMessage?.code == "path_unknown" || failure.message.contains("Pfad")) {
            let id: String
            if let file { id = file } else {
                let t = try await c.json(Title.self, "GET", "/titles/\(title)")
                let row = DVDVersion.order(t.variants, supportsMPEG2: f.video.contains(.mpeg2))
                guard let first = row.first(where: { $0.locations.contains(where: \.reachable) }) ?? row.first else {
                    throw ControlError("format_not_available", "Title has no version.")
                }
                id = first.id
            }
            var z = try streamTarget(file: id)
            z.choice = "without negotiation (server does not know /playback/negotiate)"
            z.display = Self.display(try? await self.file(id))
            return z
        }
        // Fetch the frame rates of the versions only if there is something to choose (without MPEG-2 also if the
        // requested version is missing: then perhaps its conversion)
        let supportsMPEG2 = f.video.contains(.mpeg2)
        var variants: [File] = []
        if file == nil ? response.offers.count > 1 : !supportsMPEG2 && !response.offers.contains(where: { $0.fileId == file }) {
            variants = (try? await c.json(Title.self, "GET", "/titles/\(title)"))?.variants ?? []
        }
        let choice = VersionSelection.choose(response, variants: variants, file: file, smoothing: smoothing, supportsMPEG2: supportsMPEG2)
        // DVD without MPEG-2 and not yet converted: the server suggests `convert_video`; the detail page shows the card
        if choice == nil, let v = response.suggestion, v.job?.kind == .convertVideo {
            throw ControlError("transcode_required", "This DVD must be converted once for this device: \(v.text) "
                               + "(job_create with title_id \(title)).", status: 409,
                               serverMessage: Message(v.textCode ?? "suggestion_convert_video",
                                                      (v.textValues ?? [:]).merging(["file_id": .text(v.job?.fileId ?? "")]) { a, _ in a }),
                               display: String(localized: "This DVD needs to be converted once for this device."))
        }
        // No storage location reachable (available_reason): clear message with the reason from the title list instead of
        // "no version fits"; nothing is retried
        if choice == nil, !response.rejected.isEmpty,
           response.suggestion?.action == .checkSource || response.rejected.allSatisfy({ $0.reasons.contains { $0.code == .sourceOffline } }) {
            throw Availability.notAvailable(title: title, reason: Availability.reason(title) ?? "")
        }
        guard let choice, let target = ServerProtocol.shared.url(choice.offer.url, address: e.address) else {
            let list = response.rejected.flatMap { $0.reasons.map(\.text) }
            let reasons = list.isEmpty ? "no version fits" : list.joined(separator: "; ")
            // UI: the same reasons in the app's language (server message codes)
            let translated = response.rejected.flatMap { $0.reasons.map(\.display) }
            let display = translated.isEmpty ? String(localized: "Cannot be played: no version fits.")
                                             : String(localized: "Cannot be played: \(translated.joined(separator: "; "))")
            throw ControlError("format_not_available", "Cannot be played: \(reasons)", display: display)
        }
        var header: [String: String] = [:]
        if let token { header["Authorization"] = "Bearer \(token)" }
        let selected = choice.offer
        if variants.isEmpty, selected.container == .img || selected.container == .iso || selected.container == nil {
            variants = (try? await c.json(Title.self, "GET", "/titles/\(title)"))?.variants ?? []
        }
        let pl = variants.first { $0.id == selected.fileId }?.tech.playlist
        let playlist = pl?.name
        // Engine: Blu-ray playlist as file name ("00800.mpls"), DVD title as number (server: "title-3", number 3)
        let enginePlaylist: String? = pl.flatMap { p in
            p.name.lowercased().hasSuffix(".mpls") ? p.name : LegacyV1.dvdTitleName(p.name).lowercased().hasPrefix("title-") ? String(p.number) : nil
        }
        var text = "Negotiated: \(selected.fileId) \(selected.kind.rawValue) \(selected.suitability.rawValue) \(selected.hdrEffective?.rawValue ?? "-")"
        if let r = choice.frameRate { text += String(format: " %.3f fps", r) }
        text += ", \(choice.reason)"
        if let one = selected.limitations, !one.isEmpty { text += " [\(one.map(\.text).joined(separator: "; "))]" }
        if let playlist { text += ", playlist \(playlist)" }
        // Companion audio: audio tracks from the audio file (different `file_id` than the version)
        let companionAudio = CompanionAudio.tracks(selected, address: e.address)
        if !companionAudio.isEmpty {
            text += ", companion audio " + companionAudio.map { "\($0.language ?? "und") \($0.fileID ?? "?")#\($0.track)" }.joined(separator: " ")
        }
        let place = selected.locationId
            ?? URLComponents(url: target, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "location" || $0.name == LegacyV1.wireName("location") }?.value
        if let place { text += ", location \(place)" }
        // Server aspect ratio as the engine's fallback; without loaded versions one request `GET /files/{id}`
        let selectedFile: File? = if let d = variants.first(where: { $0.id == selected.fileId }) { d }
                                     else { try? await self.file(selected.fileId) }
        let display = Self.display(selectedFile)
        if let display { text += ", display \(display.width)x\(display.height)" }
        let files = (selected.subtitles ?? []).filter { $0.file != nil || $0.track >= ServerSubtitleFiles.firstTrack }
        if !files.isEmpty { text += ", subtitle files " + files.map { "\($0.track) \($0.method.rawValue)" }.joined(separator: " ") }
        // UHD disc image: second negotiation for the system player (server HLS remux, task Engine 52)
        var hls: URL?
        if HLSDiscImage.isEnabled, HLSDiscImage.comesInQuestion(selected, file: selectedFile) {
            let a2 = NegotiateRequest(titleId: title, deviceId: e.activeDeviceID, capabilities: HLSDiscImage.capabilities(f),
                                       languages: b.isEmpty ? nil : b)
            if let response2 = try? await c.json(NegotiateResponse.self, "POST", "/playback/negotiate", body: CompanionAudio.request(a2)),
               let r = HLSDiscImage.offer(response2, file: selected.fileId),
               let u = ServerProtocol.shared.url(r.url, address: e.address) {
                if let tech = selectedFile?.tech, !HLSAudioFit.fits(r, tech: tech, languages: b) {
                    text += ", HLS remux without equivalent audio in the preferred language, own engine"
                } else {
                    hls = u
                    text += ", HLS remux \(r.hdrEffective?.rawValue ?? "-")"
                    let hlsAudio = (r.audio ?? []).filter { CompanionAudio.isCompanionAudio($0, in: r) }
                    if !hlsAudio.isEmpty { text += " with companion audio \(hlsAudio.compactMap(\.language).joined(separator: ","))" }
                    if let one = r.limitations, !one.isEmpty { text += " [\(one.map(\.text).joined(separator: "; "))]" }
                }
            } else {
                text += ", no HLS offer (server without hls_disc_image?)"
            }
        }
        return PlaybackTarget(url: target, header: header, session: playbackSession, fileID: selected.fileId, choice: text,
                           playlist: enginePlaylist, location: place, display: display, subtitles: selected.subtitles, hls: hls,
                           companionAudio: companionAudio)
    }

    /// Original of a version via HTTP range (`GET /files/{id}/stream`), token in the header; with `location` from
    /// exactly this location (otherwise the server chooses the fastest reachable one).
    func streamTarget(file: String, location: String? = nil) throws -> PlaybackTarget {
        guard let e = entered, paired, let token else {
            throw ControlError("no_server", "No paired server; call server_connect and server_pair first.")
        }
        let path = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? file
        var k = URLComponents(string: "/api/v2/files/\(path)/stream")
        if let location { k?.queryItems = [URLQueryItem(name: "location", value: location)] }
        guard let relative = k?.string, let url = ServerProtocol.shared.url(relative, address: e.address) else {
            throw ControlError("invalid_request", "Server address unreadable.", status: 400)
        }
        return PlaybackTarget(url: url, header: ["Authorization": "Bearer \(token)"], session: playbackSession, fileID: file,
                           location: location)
    }

    @ObservationIgnored private var _playbackSession: (key: String, session: URLSession)?

    /// URLSession for the engine's range reader, with a pinned key; one per server and pin.
    var playbackSession: URLSession? {
        guard let e = entered, e.address.hasPrefix("https") else { return nil }
        let key = e.address + "|" + (e.fingerprint ?? "")
        if let a = _playbackSession, a.key == key { return a.session }
        _playbackSession?.session.finishTasksAndInvalidate()
        let k = URLSessionConfiguration.ephemeral
        k.httpMaximumConnectionsPerHost = 4
        k.timeoutIntervalForRequest = 30
        let s = URLSession(configuration: k, delegate: CertificatePinner(e.fingerprint), delegateQueue: nil)
        _playbackSession = (key, s)
        return s
    }

    final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func once() -> Bool {
            lock.withLock {
                if done { return false }
                done = true
                return true
            }
        }
    }
}

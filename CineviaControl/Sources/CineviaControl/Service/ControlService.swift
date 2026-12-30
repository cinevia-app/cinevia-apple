import CineviaMCP
import CineviaProtocol
import Foundation
import Network

/// Fixed settings of a service.
public struct ControlConfiguration: Sendable {
    /// For MCP `serverInfo.name` and the entry in Claude Code, e.g. "cinevia-app".
    public var serviceName: String
    /// Display name of the product (MCP `serverInfo.title`, certificate).
    public var productName: String
    public var version: String
    /// Bonjour service, e.g. `_cinevia-app._tcp`.
    public var bonjourType: String
    /// Name on the network (Bonjour instance), e.g. "Living room".
    public var deviceName: String
    /// Port for HTTP on 127.0.0.1 (0 = any, nil = off).
    public var loopbackPort: UInt16?
    /// Port for HTTPS on the LAN (0 = any, nil = off).
    public var lanPort: UInt16?
    /// Allowed `Origin` values (browser). Empty: every request with an origin is rejected (403).
    public var allowedOrigins: [String]
    public var limits: Limits
    /// Only paired remote controls (role `remote`) and pairing one: no MCP, no description, no other access grants.
    /// This is how the app listens as delivered, while "API & MCP" is off.
    public var remoteOnly = false
    /// Pairing and access grants with the role `remote` are accepted (setting "Allow remote control …")
    public var remoteAllowed = true
    /// tvos, ios, macos; in the TXT record, so that a remote control can tell what it has found
    public var platform = ""
    /// Pages the service itself serves under `/cockpit/` (file name -> content); empty: there is no `/cockpit/`. The app
    /// fills this only in test mode (build 12, cockpit in the browser). With pages, the own origin of the addressed
    /// address counts as allowed, otherwise the page could not call its own interface.
    public var pages: [String: ControlPage] = [:]
    /// Takes an invitation from an iPhone while its QR code is shown
    public var receiver = InvitationReceiver()

    public static let defaultLoopbackPort: UInt16 = 47811
    public static let defaultLanPort: UInt16 = 47812

    public init(serviceName: String, productName: String, version: String, bonjourType: String, deviceName: String,
                loopbackPort: UInt16? = defaultLoopbackPort, lanPort: UInt16? = nil, allowedOrigins: [String] = [],
                limits: Limits = Limits()) {
        self.serviceName = serviceName
        self.productName = productName
        self.version = version
        self.bonjourType = bonjourType
        self.deviceName = deviceName
        self.loopbackPort = loopbackPort
        self.lanPort = lanPort
        self.allowedOrigins = allowedOrigins
        self.limits = limits
    }
}

/// A fixed file for `/cockpit/` (HTML, script, style). Never contains a secret: it goes out without a token.
public struct ControlPage: Sendable, Equatable {
    public var mime: String
    public var data: Data

    public init(mime: String, data: Data) {
        self.mime = mime
        self.data = data
    }

    public init(mime: String, text: String) { self.init(mime: mime, data: Data(text.utf8)) }

    /// Headers of every page: load nothing from outside, do not allow embedding, pass nothing on, do not cache.
    public static let header: [(String, String)] = [
        ("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' blob:; connect-src 'self'; "
            + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'"),
        ("X-Frame-Options", "DENY"), ("X-Content-Type-Options", "nosniff"), ("Referrer-Policy", "no-referrer"),
        ("Cache-Control", "no-store"),
    ]
}

/// Run state for the user interface.
public struct ServiceState: Sendable, Equatable {
    public var running = false
    public var loopbackPort: UInt16?
    public var lanPort: UInt16?
    public var lanAddresses: [String] = []
    public var failure: String?
    public var fingerprint: String?

    public init() {}
}

/// The service: HTTP on 127.0.0.1, HTTPS on the LAN (with Bonjour), REST under `/api/v2` and MCP under `/mcp`.
/// `process` can be tested without a network.
public final class ControlService: @unchecked Sendable {
    public let configuration: ControlConfiguration
    public let catalog: ControlCatalog
    public let accessGrants: AccessGrantList
    public let pairing: Pairing
    public let mcp: MCPServer
    let transport: StreamableHTTPTransport
    let tls: TLSIdentity.Loaded?
    let deviceID: String
    private let waitQueue = DispatchQueue(label: "control.service")
    private let lock = NSLock()
    private var listener: [NWListener] = []
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    private var _state = ServiceState()
    private var failedLogins: [String: [Date]] = [:]
    public var stateChanged: (@Sendable (ServiceState) -> Void)?

    public init(configuration: ControlConfiguration, catalog: ControlCatalog, accessGrants: AccessGrantList, pairing: Pairing,
                tls: TLSIdentity.Loaded?, deviceID: String) {
        self.configuration = configuration
        self.catalog = catalog
        self.accessGrants = accessGrants
        self.pairing = pairing
        self.tls = tls
        self.deviceID = deviceID
        let fp = tls.map { SelfSignedCertificate.withColons($0.info.fingerprint) }
        pairing.fingerprint = { fp }
        mcp = MCPServer(
            info: ServerInfo(name: configuration.serviceName, title: configuration.productName, version: configuration.version),
            instructions: Self.instructions(configuration),
            tools: catalog.mcpTools,
            resources: ControlResources(catalog: catalog),
            proto: { Audit.info("mcp: \($0)") })
        transport = StreamableHTTPTransport(server: mcp, path: "/mcp", token: nil, allowedOrigins: configuration.allowedOrigins)
    }

    static func instructions(_ k: ControlConfiguration) -> String {
        """
        Controls the app \(k.productName) on "\(k.deviceName)" (video player with its own engine). \
        Start with get_state or get_view. Play with start_playback (address, title_id or playlist), \
        control with control_playback (commands as on the media library server). Numbers instead of images: get_view and \
        diagnose before screenshot. Tools with role manage need a matching access grant. \
        Search and play a title: search with the text, ask back on several results, then start_playback with \
        title_id or address. Audio track by language: list_tracks, then select_audio_track with language (e.g. de). \
        Resources: control://state, control://view, control://catalog/search?text=... \
        Error -32015 means too fast: wait data.retry_after_ms. Before the token expires call renew_token.
        """
    }

    public var state: ServiceState { lock.withLock { _state } }

    // MARK: Request

    public func process(_ a: HTTPRequest, _ h: Origin) async -> HTTPResponse {
        let path = a.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? a.path
        // Host (DNS rebinding): a foreign domain pointing at this device does not get through.
        guard let host = a.header["host"] else { return Response.problem(400, "host_missing", "Host missing.") }
        guard Watchdog.isHostAllowed(host, origin: h, tls: tls?.info) else {
            Audit.warningText("403 Host \(host) von \(h.address ?? "?")")
            return Response.problem(403, "host_rejected", "Host \(host) is not allowed.")
        }
        // Own origin: only with pages from the app, and only exactly the address this request arrived at
        let own = configuration.pages.isEmpty ? nil : (h.tls ? "https://" : "http://") + host
        if let origin = a.header["origin"], origin != own, !configuration.allowedOrigins.contains(origin) {
            Audit.warningText("403 Origin \(origin) von \(h.address ?? "?")")
            return Response.problem(403, "origin_rejected", "Origin \(origin) is not allowed.")
        }
        if ["POST", "PUT", "PATCH"].contains(a.method), !a.body.isEmpty {
            guard a.header["content-type"]?.lowercased().hasPrefix("application/json") == true else {
                return Response.problem(415, "content_type", "Content-Type must be application/json.")
            }
        }

        if configuration.remoteOnly, path == "/mcp" || path.hasPrefix("/cockpit") || path == "/api/v2/openapi.json" || path == "/api/v2/docs" {
            return Response.problem(404, "not_found", "Not available.")
        }
        if path == "/mcp" {
            switch register(a, h) {
            case .rejected(let response): return response
            case .ok(let z): return await mcpRequest(a, Caller(access: z, address: h.address, method: "mcp"))
            }
        }
        if path == "/api/v2" || path.hasPrefix("/api/v2/") {
            let under = String(path.dropFirst("/api/v2".count))
            if let open = await publicRoute(a, under, h) { return open }
            switch register(a, h) {
            case .rejected(let response): return response
            case .ok(let z) where !configuration.remoteAllowed && z.role == .remote:
                return Response.problem(403, "remote_off", "Remote control is off on this device.")
            case .ok(let z) where configuration.remoteOnly && z.role != .remote:
                Audit.warningText("403 \(z.name): only remote controls while the control API is off")
                return Response.problem(403, "role_missing", "The control API is off.")
            case .ok(let z): return await rest(a, under, Caller(access: z, address: h.address, method: "rest"))
            }
        }
        if !configuration.pages.isEmpty, path == "/cockpit" || path.hasPrefix("/cockpit/") {
            guard a.method == "GET" || a.method == "HEAD" else {
                return Response.problem(405, "method_not_allowed", "/cockpit/ only with GET.", header: [("Allow", "GET, HEAD")])
            }
            if path == "/cockpit" { return HTTPResponse(status: 308, header: [("Location", "/cockpit/")] + ControlPage.header, content: .data(Data())) }
            let name = String(path.dropFirst("/cockpit/".count))
            guard let s = configuration.pages[name.isEmpty ? "index.html" : name] else {
                return Response.problem(404, "not_found", "This file does not exist under /cockpit/.", header: ControlPage.header)
            }
            return HTTPResponse(status: 200, header: [("Content-Type", s.mime)] + ControlPage.header, content: .data(a.method == "HEAD" ? Data() : s.data))
        }
        return Response.problem(404, "not_found", "Available here: /mcp and /api/v2.")
    }

    private func mcpRequest(_ a: HTTPRequest, _ who: Caller) async -> HTTPResponse {
        var response = await Caller.$current.withValue(who) { await transport.process(a) }
        if case .stream(let generator) = response.content {
            // The stream only runs while sending; the caller must apply there as well (progress, SSE).
            response.content = .stream { writer in await Caller.$current.withValue(who) { await generator(writer) } }
        }
        return response
    }

    // MARK: Authentication

    private func register(_ a: HTTPRequest, _ h: Origin) -> Login {
        let who = h.address ?? "?"
        if locked(who) {
            return .rejected(Response.problem(429, "too_many_failed_attempts", "Too many wrong tokens, please wait a minute.",
                                            header: [("Retry-After", "60")]))
        }
        let header = a.header["authorization"] ?? ""
        guard header.count > 7, header.prefix(7).lowercased() == "bearer " else {
            Audit.warningText("401 without bearer from \(who) on \(a.method) \(a.path)")
            return .rejected(Response.problem(401, "not_authenticated", "Bearer token missing.", header: [("WWW-Authenticate", "Bearer")]))
        }
        let token = header.dropFirst(7).trimmingCharacters(in: .whitespaces)
        switch accessGrants.check(token, address: h.address) {
        case .valid(let z):
            return .ok(z)
        case .expired(let z):
            Audit.warningText("401 token expired (\(z.name)) from \(who)")
            return .rejected(Response.problem(401, "token_expired", "Token expired, please pair again.",
                                            header: [("WWW-Authenticate", "Bearer error=\"invalid_token\"")]))
        case .unknown:
            recordFailedAttempt(who)
            Audit.warningText("401 wrong token from \(who) on \(a.method) \(a.path)")
            return .rejected(Response.problem(401, "not_authenticated", "Unknown token.",
                                            header: [("WWW-Authenticate", "Bearer error=\"invalid_token\"")]))
        }
    }

    private func locked(_ who: String) -> Bool {
        lock.withLock {
            let now = Date()
            let l = (failedLogins[who] ?? []).filter { now.timeIntervalSince($0) < 60 }
            failedLogins[who] = l
            return l.count >= 10
        }
    }

    private func recordFailedAttempt(_ who: String) {
        lock.withLock { failedLogins[who, default: []].append(Date()) }
    }

    // MARK: Without authentication

    private func publicRoute(_ a: HTTPRequest, _ under: String, _ h: Origin) async -> HTTPResponse? {
        switch (a.method, under) {
        case ("GET", "/health"):
            var o: [String: JSONValue] = ["status": "ok", "version": .text(configuration.version), "mcp": "/mcp", "api": "/api/v2",
                                         "pairing": "/api/v2/pairing", "device_id": .text(deviceID)]
            if let fp = tls?.info.fingerprint { o["fingerprint"] = .text(SelfSignedCertificate.withColons(fp)) }
            return Response.json(200, .object(o))
        case ("GET", "/openapi.json"):
            return Response.json(200, OpenAPI.generate(catalog, configuration: configuration))
        case ("GET", "/docs"):
            return HTTPResponse(status: 200, header: [("Content-Type", "text/html; charset=utf-8")],
                               content: .data(Data(OpenAPI.redocHTML(title: configuration.productName).utf8)))
        case ("POST", "/handover") where h.tls:
            return await configuration.receiver.receive(a.body)
        case ("POST", "/pairing"):
            let asRemote = configuration.remoteOnly || Self.query(a.path).contains { $0 == ("scope", "remote") }
            if asRemote, !configuration.remoteAllowed { return Response.problem(403, "remote_off", "Remote control is off on this device.") }
            do {
                let request = try JSONDecoder().decode(PairingRequest.self, from: a.body)
                let v = try pairing.requests(request, address: h.address, role: asRemote ? .remote : nil)
                return Response.json(201, try JSONValue.off(v))
            } catch let f as ControlError {
                return Response.problem(f.status, f.code, f.message)
            } catch {
                return Response.problem(400, "invalid_request", "PairingRequest unreadable: device_name, device_kind, platform required.")
            }
        default:
            break
        }
        let parts = under.split(separator: "/").map(String.init)
        guard parts.first == "pairing", parts.count >= 2 else { return nil }
        let id = parts[1]
        if parts.count == 2, a.method == "GET" {
            guard let v = pairing.status(id) else { return Response.problem(404, "not_found", "Pairing \(id) does not exist.") }
            return Response.json(200, (try? JSONValue.off(v)) ?? .null)
        }
        if parts.count == 2, a.method == "DELETE" {
            guard pairing.withdraw(id) else { return Response.problem(404, "not_found", "Pairing \(id) is not waiting.") }
            return Response.json(200, ["status": "discarded"])
        }
        if parts.count == 3, parts[2] == "confirm", a.method == "POST" {
            do {
                let b = try JSONDecoder().decode(PairingConfirmation.self, from: a.body)
                let e = try pairing.confirm(id, code: b.code)
                return Response.json(200, try JSONValue.off(e))
            } catch let f as ControlError {
                return Response.problem(f.status, f.code, f.message)
            } catch {
                return Response.problem(400, "invalid_request", "Expected {\"code\": \"123456\"}.")
            }
        }
        return Response.problem(405, "method_not_allowed", "Method \(a.method) is not available here.")
    }

    // MARK: REST

    private func rest(_ a: HTTPRequest, _ under: String, _ who: Caller) async -> HTTPResponse {
        guard let (w, pathParameters) = catalog.route(a.method, under) else {
            let m = catalog.methods(forValue: under)
            if !m.isEmpty {
                return Response.problem(405, "method_not_allowed", "Allowed: \(m.joined(separator: ", "))",
                                       header: [("Allow", m.joined(separator: ", "))])
            }
            return Response.problem(404, "not_found", "\(a.method) /api/v2\(under) does not exist; list at /api/v2/docs.")
        }
        var arguments: [String: JSONValue] = [:]
        for (k, v) in Self.query(a.path) { arguments[k] = Self.convert(v, schema: w.input["properties"]?[k]) }
        if !a.body.isEmpty {
            guard case .object(let o)? = try? JSONValue.readInto(a.body) else {
                return Response.problem(400, "invalid_json", "Body must be a JSON object.")
            }
            arguments.merge(o) { _, new in new }
        }
        for (k, v) in pathParameters { arguments[k] = .text(v) }
        let input = JSONValue.object(arguments)
        let violations = SchemaChecker.check(input, against: w.input)
        if !violations.isEmpty {
            return Response.problem(400, "invalid_input", violations.joined(separator: "; "))
        }
        do {
            let e = try await Caller.$current.withValue(who) { try await w.runFrom(input) }
            if e.isError { return Response.problem(422, "tool_error", e.text) }
            let structure = e.structure ?? ["text": .text(e.text)]
            if case .binary(let field, let type, let fields) = w.route.response, let b64 = structure[field]?.text, let d = Data(base64Encoded: b64) {
                // The type of the data is in `mime` (image/png or image/jpeg), otherwise the route's type applies
                var header = [("Content-Type", structure["mime"]?.text.flatMap { $0.hasPrefix("image/") ? $0 : nil } ?? type)]
                for (f, k) in fields.sorted(by: { $0.key < $1.key }) {
                    guard let value = structure[f] else { continue }
                    let t: String
                    switch value {
                    case .text(let x): t = x
                    case .whole(let x): t = String(x)
                    case .number(let x): t = String(x)
                    case .bool(let x): t = x ? "true" : "false"
                    default: continue
                    }
                    // Headers only ASCII without control characters; umlauts etc. percent-encoded
                    let escaped = t.addingPercentEncoding(withAllowedCharacters: .init(charactersIn: " !#$&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[]^_`abcdefghijklmnopqrstuvwxyz{|}~")) ?? ""
                    header.append((k, escaped))
                }
                return HTTPResponse(status: 200, header: header, content: .data(d))
            }
            return Response.json(200, structure)
        } catch let f as ToolError {
            let status = f.data?["status"]?.whole ?? 422
            // 503 (e.g. server_not_connected shortly after launch): try again later
            return Response.problem(status, f.data?["code"]?.text ?? "tool_error", f.message,
                                   header: status == 503 ? [("Retry-After", "5")]
                                       : status == 429 ? [("Retry-After", "\(f.data?["retry_after_s"]?.whole ?? 1)")] : [],
                                   addition: ["detail_code": f.data?["detail_code"], "detail_values": f.data?["detail_values"]])
        } catch let f as RPCError {
            switch f.code {
            case InHouseCode.roleMissing: return Response.problem(403, "role_missing", f.message)
            case InHouseCode.appStalled:
                // app_not_responding: main thread stuck (MainThreadCheck.frist); app_stalled: deadline of the tool
                return Response.problem(503, f.data?["reason"]?.text ?? "app_stalled", f.message, header: [("Retry-After", "5")])
            case InHouseCode.notAvailable: return Response.problem(501, "not_supported", f.message)
            case InHouseCode.rateLimited:
                let s = max(1, ((f.data?["retry_after_ms"]?.whole ?? 1000) + 999) / 1000)
                return Response.problem(429, "too_many_calls", f.message, header: [("Retry-After", "\(s)")])
            default: return Response.problem(500, "internal", f.message)
            }
        } catch {
            return Response.problem(500, "internal", "\(error)")
        }
    }

    static func query(_ target: String) -> [(String, String)] {
        guard let q = target.split(separator: "?", maxSplits: 1).dropFirst().first else { return [] }
        return q.split(separator: "&").compactMap { part in
            let kv = part.split(separator: "=", maxSplits: 1).map { String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0) }
            guard let k = kv.first, !k.isEmpty else { return nil }
            return (k, kv.count > 1 ? kv[1] : "")
        }
    }

    /// Query parameters by the type in the schema (number, boolean, list with commas).
    static func convert(_ s: String, schema: JSONValue?) -> JSONValue {
        let type = schema?["type"]?.text
        switch type {
        case "integer": return Int(s).map(JSONValue.whole) ?? .text(s)
        case "number": return Double(s).map(JSONValue.number) ?? .text(s)
        case "boolean":
            switch s.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no", "no": return false
            default: return .text(s)
            }
        case "array": return .list(s.split(separator: ",").map { convert(String($0), schema: schema?["items"]) })
        default: return .text(s)
        }
    }

    // MARK: Network

    /// Starts the listeners; returns when they are ready (or fail).
    public func start() async throws {
        stop()
        var new: [(NWListener, Bool)] = []
        if let port = configuration.loopbackPort {
            let p = NWParameters.tcp
            p.allowLocalEndpointReuse = true
            p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
            new.append((try NWListener(using: p), false))
        }
        if let port = configuration.lanPort {
            guard let tls else { throw ControlError("tls", "LAN needs a TLS certificate.", status: 500) }
            let options = NWProtocolTLS.Options()
            if let id = sec_identity_create(tls.identity) {
                sec_protocol_options_set_local_identity(options.securityProtocolOptions, id)
            }
            sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
            let p = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
            p.allowLocalEndpointReuse = true
            let l = try NWListener(using: p, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port) ?? .any)
            l.service = NWListener.Service(name: configuration.deviceName, type: configuration.bonjourType, domain: nil,
                                           txtRecord: NWTXTRecord(bonjourTXT()))
            new.append((l, true))
        }
        var ports: [Bool: UInt16] = [:]
        do {
            for (l, isTLS) in new {
                ports[isTLS] = try await ready(l, tls: isTLS)
            }
        } catch {
            new.forEach { $0.0.cancel() }
            updateState { $0.running = false; $0.failure = "\(error)" }
            throw error
        }
        lock.withLock { listener = new.map(\.0) }
        updateState {
            $0.running = true
            $0.loopbackPort = ports[false]
            $0.lanPort = ports[true]
            $0.lanAddresses = ports[true] == nil ? [] : NetworkInfo.lanAddresses()
            $0.failure = nil
            $0.fingerprint = tls?.info.fingerprint
        }
        Audit.info("Control API running: \(ports[false].map { "http://127.0.0.1:\($0)" } ?? "no loopback"), \(ports[true].map { "https://*:\($0) (Bonjour \(configuration.bonjourType))" } ?? "no LAN")")
    }

    public func stop() {
        let (l, v) = lock.withLock {
            let r = (listener, Array(connections.values))
            listener = []
            connections = [:]
            return r
        }
        l.forEach { $0.cancel() }
        v.forEach { $0.closeHandle() }
        mcp.stopListener()
        if !l.isEmpty {
            updateState { $0.running = false; $0.loopbackPort = nil; $0.lanPort = nil }
            Audit.info("Control API stopped")
        }
    }

    public func bonjourTXT() -> [String: String] {
        var t = ["path": "/mcp", "api": "/api/v2", "version": configuration.version, "id": deviceID, "platform": configuration.platform]
        if configuration.remoteAllowed { t["remote"] = "1" }
        if let fp = tls?.info.fingerprint {
            t["tls"] = "1"
            t["fingerprint"] = fp
        }
        return t
    }

    private func ready(_ l: NWListener, tls isTLS: Bool) async throws -> UInt16 {
        let limits = configuration.limits
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return c.cancel() }
            let tooMany = self.lock.withLock { self.connections.count >= limits.connections }
            if tooMany {
                Audit.warningText("Connection rejected: more than \(limits.connections) open")
                return c.cancel()
            }
            let v = HTTPConnection(c, tls: isTLS, limits: limits, waitQueue: self.waitQueue,
                                   editor: { [weak self] a, h in
                                       guard let self else { return HTTPResponse(status: 503) }
                                       return await self.process(a, h)
                                   },
                                   onEnd: { [weak self] in self?.forget(ObjectIdentifier(c)) })
            self.lock.withLock { self.connections[ObjectIdentifier(c)] = v }
            v.start()
        }
        let once = Deadline.OnceFlag<UInt16>()
        return try await withCheckedThrowingContinuation { k in
            once.set(k)
            l.stateUpdateHandler = { [weak self] z in
                switch z {
                case .ready: once.done(.success(l.port?.rawValue ?? 0))
                case .failed(let f):
                    // Port in use (another instance, e.g. the Mac app with the same port): own code, the hub then tries
                    // again (ControlHub.waitForPort)
                    let code = { if case .posix(.EADDRINUSE) = f { return "port_in_use" }; return "listener" }()
                    if !once.done(.failure(ControlError(code, "Listener fails: \(f)", status: 500))) {
                        Audit.failure("Listener failed: \(f)")
                        self?.updateState { $0.failure = "Listener failed: \(f)" }
                    }
                case .cancelled: once.done(.failure(ControlError("listener", "Listener cancelled", status: 500)))
                default: break
                }
            }
            l.start(queue: waitQueue)
        }
    }

    private func forget(_ id: ObjectIdentifier) {
        _ = lock.withLock { connections.removeValue(forKey: id) }
    }

    private func updateState(_ f: (inout ServiceState) -> Void) {
        let z = lock.withLock {
            f(&_state)
            return _state
        }
        stateChanged?(z)
    }
}

enum Response {
    static func json(_ status: Int, _ w: JSONValue, header: [(String, String)] = []) -> HTTPResponse {
        HTTPResponse(status: status, header: [("Content-Type", "application/json")] + header, content: .data(w.data()))
    }

    /// RFC 9457 as at the server: `type: about:blank`, `title` = status text, message in `detail`, stable `code`.
    /// `addition`: further fields when set (e.g.
    /// `detail_code`/`detail_values` from a message of the server)
    static func problem(_ status: Int, _ code: String, _ detail: String, header: [(String, String)] = [],
                        addition: [String: JSONValue?] = [:]) -> HTTPResponse {
        var o: [String: JSONValue] = ["type": "about:blank", "title": .text(HTTPConnection.statustext(status)), "status": .whole(status),
                                     "code": .text(code), "detail": .text(detail)]
        for (k, v) in addition { if let v { o[k] = v } }
        let w = JSONValue.object(o)
        return HTTPResponse(status: status, header: [("Content-Type", "application/problem+json")] + header, content: .data(w.data()))
    }
}

enum Login {
    case ok(AccessGrant)
    case rejected(HTTPResponse)
}

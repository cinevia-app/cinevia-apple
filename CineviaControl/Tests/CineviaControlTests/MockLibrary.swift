import CineviaMCP
import CineviaProtocol
import Foundation
import Network
@testable import CineviaControl

/// Small media library server for the tests of the server path, per protocol/openapi.yaml:
/// pairing (code 123456), PATCH /devices/{id}, PUT /devices/{id}/state, GET /events (SSE),
/// POST /devices/{id}/commands and /playback (409 when the device is not connected).
/// HTTPS on 127.0.0.1 with a self-signed certificate, so pinning is tested as well.
final class MockLibrary: @unchecked Sendable {
    static let code = "123456"
    static let deviceID = "ger-test"
    static let deviceToken = "srv-device"
    /// Token of another client (remote) that sends commands to the device.
    static let controlToken = "srv-control"

    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    private let waitQueue = DispatchQueue(label: "mock-library")
    let tls: TLSIdentity.Loaded
    private(set) var port: UInt16 = 0

    // Observable for the tests
    private var _capabilities: Capabilities?
    private var _states: [PlaybackState] = []
    private var _connected = 0
    private var _sseRequests = 0
    private var _lastEventIDHeader: String?
    private var _pairingRequest: PairingRequest?
    private var _pending: [JSONValue] = []
    private var _nextID = 100
    private var _disconnect = false
    /// Events `server.…` for every stream (announced restart, server session 42)
    private var _serverEvents: [(String, JSONValue)] = []
    private var _sseAddress: String?
    /// Path with query of the last request to /events (filter `types`)
    var sseAddress: String? { lock.withLock { _sseAddress } }
    func serverEvent(_ type: String, _ data: JSONValue) { lock.withLock { _serverEvents.append((type, data)) } }
    /// Device token locked: everything with it returns 401.
    var locked: Bool {
        get { lock.withLock { _locked } }
        set { lock.withLock { _locked = newValue } }
    }
    private var _locked = false
    /// Like the Pi server (as of 08.11.2026): no `/devices` routes, 404 "Unknown path".
    var withoutDeviceRoutes: Bool {
        get { lock.withLock { _withoutDeviceRoutes } }
        set { lock.withLock { _withoutDeviceRoutes = newValue } }
    }
    private var _withoutDeviceRoutes = false

    /// Request limit like the server since session 17: the next n requests get 429 with this `Retry-After`
    func limit(_ n: Int, retryAfter: String?) { lock.withLock { _limit = n; _retryAfter = retryAfter } }
    private var _limit = 0
    private var _retryAfter: String?
    /// All requests and their times (for checking the waiting time)
    var requests: [Date] { lock.withLock { _requests } }
    private var _requests: [Date] = []

    var capabilities: Capabilities? { lock.withLock { _capabilities } }
    var states: [PlaybackState] { lock.withLock { _states } }
    var connected: Bool { lock.withLock { _connected > 0 } }
    var sseRequests: Int { lock.withLock { _sseRequests } }
    var lastEventIDHeader: String? { lock.withLock { _lastEventIDHeader } }
    var pairingRequest: PairingRequest? { lock.withLock { _pairingRequest } }
    var address: String { "https://127.0.0.1:\(port)" }
    var fingerprint: String { tls.info.fingerprint }

    init() throws {
        tls = try TLSIdentity(store: InMemoryStore(), organization: "Mock library")
            .loadOrCreate(dnsNames: ["localhost"], ipAddresses: ["127.0.0.1"])
    }

    func start() async throws {
        let options = NWProtocolTLS.Options()
        if let id = sec_identity_create(tls.identity) {
            sec_protocol_options_set_local_identity(options.securityProtocolOptions, id)
        }
        let p = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
        p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let l = try NWListener(using: p)
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return c.cancel() }
            let v = HTTPConnection(c, tls: true, limits: Limits(), waitQueue: self.waitQueue,
                                   editor: { [weak self] a, _ in await self?.process(a) ?? HTTPResponse(status: 503) },
                                   onEnd: { [weak self] in _ = self?.lock.withLock { self?.connections.removeValue(forKey: ObjectIdentifier(c)) } })
            self.lock.withLock { self.connections[ObjectIdentifier(c)] = v }
            v.start()
        }
        listener = l
        port = try await withCheckedThrowingContinuation { (k: CheckedContinuation<UInt16, Error>) in
            let once = Deadline.OnceFlag<UInt16>()
            once.set(k)
            l.stateUpdateHandler = { z in
                switch z {
                case .ready: once.done(.success(l.port?.rawValue ?? 0))
                case .failed(let f): once.done(.failure(f))
                default: break
                }
            }
            l.start(queue: waitQueue)
        }
    }

    func stop() {
        cutStream()
        listener?.cancel()
        let v = lock.withLock { Array(connections.values) }
        v.forEach { $0.closeHandle() }
    }

    /// Ends open SSE streams from the server side (server restart, network gone).
    func cutStream() { lock.withLock { _disconnect = true } }

    // MARK: Routes

    /// Like a server 1.0: only `/api/v1` (German names), 404 on `/api/v2`. The mock answers in v2 and translates at
    /// the edge with the same table (as the server's LegacyV1 layer does).
    var v1Only: Bool {
        get { lock.withLock { _v1Only } }
        set { lock.withLock { _v1Only = newValue } }
    }
    private var _v1Only = false
    /// Paths of all requests as they arrived (with prefix)
    var paths: [String] { lock.withLock { _paths } }
    private var _paths: [String] = []

    func process(_ a: HTTPRequest) async -> HTTPResponse {
        lock.withLock { _paths.append(a.path) }
        let health = a.method == "GET" ? a.path.split(separator: "?").first.map(String.init) : nil
        if v1Only {
            guard a.path.hasPrefix(LegacyV1.v1Prefix + "/") else { return problem(404, LegacyV1.wireValue("not_found"), "Unknown path") }
            if health == LegacyV1.v1Prefix + LegacyV1.v1Path("/health") { return json(200, ["status": "ok"]) }
            var b = a
            b.path = LegacyV1.v2Prefix + LegacyV1.v2Path(String(a.path.dropFirst(LegacyV1.v1Prefix.count)))
            if !a.body.isEmpty, let v = try? JSONValue.readInto(a.body) { b.body = LegacyV1.toV2(v).data() }
            var r = await route(b)
            switch r.content {
            case .data(let d):
                if !d.isEmpty, let v = try? JSONValue.readInto(d) { r.content = .data(LegacyV1.toV1(v).data()) }
            case .stream(let produce):
                r.content = .stream { w in await produce(V1EventWriter(inner: w)) }
            }
            return r
        }
        if health == "/api/v2/health" { return json(200, ["status": "ok"]) }
        return await route(a)
    }

    private func route(_ a: HTTPRequest) async -> HTTPResponse {
        let path = String(a.path.split(separator: "?", maxSplits: 1).first ?? "")
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0] == "api", parts[1] == "v2" else { return problem(404, "not_found", "Unknown path") }
        let rest = Array(parts.dropFirst(2))
        let token = a.header["authorization"].flatMap { $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil }
        let reject: String?? = lock.withLock {
            _requests.append(Date())
            guard _limit > 0 else { return nil }
            _limit -= 1
            return .some(_retryAfter)
        }
        if case .some(let ra) = reject {
            let w: JSONValue = ["type": "about:blank", "title": "too_many_requests", "status": 429, "code": "too_many_requests",
                               "detail": "Too many requests", "detail_code": "request_limit"]
            return HTTPResponse(status: 429, header: [("Content-Type", "application/problem+json")] + (ra.map { [("Retry-After", $0)] } ?? []),
                               content: .data(w.data()))
        }
        if a.method == "GET", rest == ["server"] {
            return json(200, ServerDetails(name: "Mock", serverId: "srv-mock", last: Last(loadavg: [15.2, 9, 4], cores: 4,
                                                                                          iowaitPercent: 95, catalogMs: 4200)))
        }

        switch (a.method, rest.first, rest.count) {
        case ("POST", "pairing", 1):
            guard let request = try? JSONDecoder().decode(PairingRequest.self, from: a.body) else {
                return problem(400, "invalid_request", "PairingRequest unreadable")
            }
            lock.withLock { _pairingRequest = request }
            return json(201, PairingProcess(id: "pair-1", status: .waiting, codeLength: 6, validUntil: "2026-11-08T23:00:00Z",
                                            fingerprint: SelfSignedCertificate.withColons(fingerprint), deviceName: request.deviceName))
        case ("POST", "pairing", 3) where rest[2] == "confirm":
            guard (try? JSONDecoder().decode(PairingConfirmation.self, from: a.body))?.code == Self.code else {
                return problem(400, "code_wrong", "Code is wrong")
            }
            return json(200, PairingResult(deviceId: Self.deviceID, token: Self.deviceToken, tokenId: "tok-1", permissions: [.read, .control]))
        default: break
        }

        guard let token, token == Self.deviceToken || token == Self.controlToken else { return problem(401, "not_authenticated", "Token fehlt") }
        if token == Self.deviceToken, locked { return problem(401, "not_authenticated", "Token widerrufen") }

        if rest.first == "devices", withoutDeviceRoutes { return problem(404, "not_found", "Unknown path \(path)", detailCode: "path_unknown") }

        switch (a.method, rest.first, rest.count) {
        case ("GET", "events", 1):
            return events(a)
        case ("PATCH", "devices", 2):
            guard rest[1] == Self.deviceID else { return problem(404, "not_found", "Device unknown") }
            guard let g = try? JSONDecoder().decode(DeviceChange.self, from: a.body) else { return problem(400, "invalid_request", "unreadable") }
            lock.withLock { _capabilities = g.capabilities }
            return HTTPResponse(status: 200, header: [("Content-Type", "application/json")], content: .data(Data("{}".utf8)))
        case ("PUT", "devices", 3) where rest[2] == "state":
            guard rest[1] == Self.deviceID else { return problem(404, "not_found", "Device unknown") }
            guard token == Self.deviceToken else { return problem(403, "permission_missing", "only the device itself") }
            guard let z = try? JSONDecoder().decode(PlaybackState.self, from: a.body) else { return problem(400, "invalid_request", "State unreadable") }
            lock.withLock { _states.append(z) }
            return HTTPResponse(status: 204)
        case ("POST", "devices", 3) where rest[2] == "commands" || rest[2] == "playback":
            guard rest[1] == Self.deviceID else { return problem(404, "not_found", "Device unknown") }
            guard var command = try? JSONValue.readInto(a.body), command.object != nil else { return problem(400, "invalid_request", "unreadable") }
            if rest[2] == "playback", case .object(var o) = command {
                o["command"] = "start"
                command = .object(o)
            }
            let id: String? = lock.withLock {
                guard _connected > 0 else { return nil }
                _nextID += 1
                _pending.append(["command_id": .text("bef-\(_nextID)"), "device_id": .text(Self.deviceID), "command": command])
                return "bef-\(_nextID)"
            }
            guard let id else { return problem(409, "device_unreachable", "Device is not connected") }
            return json(202, CommandAck(commandId: id, deviceId: Self.deviceID, deliveredAt: TimeFormat.text(Date())))
        default:
            return problem(404, "not_found", "\(a.method) \(path) unknown")
        }
    }

    private func events(_ a: HTTPRequest) -> HTTPResponse {
        lock.withLock {
            _sseRequests += 1
            _lastEventIDHeader = a.header["last-event-id"]
            _sseAddress = a.path
            _disconnect = false
        }
        return HTTPResponse(status: 200, header: [("Content-Type", "text/event-stream"), ("Cache-Control", "no-store")], content: .stream { [weak self] s in
            guard let self else { return }
            self.lock.withLock { self._connected += 1 }
            defer { self.lock.withLock { self._connected -= 1 } }
            guard s.writeFile(Data(": lebt\n\n".utf8)) else { return }
            while true {
                let (outgoing, end, nr, fromServer): ([JSONValue], Bool, Int, [(String, JSONValue)]) = self.lock.withLock {
                    let r = self._pending
                    self._pending = []
                    let s = self._serverEvents
                    self._serverEvents = []
                    return (r, self._disconnect, self._nextID, s)
                }
                if end { return }
                for (i, (type, d)) in fromServer.enumerated() {
                    let id = "s\(nr * 10 + i)"
                    let e: JSONValue = ["id": .text(id), "type": .text(type), "time": .text(TimeFormat.text(Date())), "data": d]
                    guard s.writeFile(Data("id: \(id)\nevent: \(type)\ndata: \(e.jsonText())\n\n".utf8)) else { return }
                }
                for (i, d) in outgoing.enumerated() {
                    let id = "\(nr * 10 + i)"
                    let e: JSONValue = ["id": .text(id), "type": "device.command", "time": .text(TimeFormat.text(Date())), "data": d]
                    guard s.writeFile(Data("id: \(id)\nevent: device.command\ndata: \(e.jsonText())\n\n".utf8)) else { return }
                }
                try? await Task.sleep(for: .milliseconds(50))
                // Sign of life; if it fails, the client is gone.
                guard s.writeFile(Data(": lebt\n\n".utf8)) else { return }
            }
        })
    }

    private func json(_ status: Int, _ w: some Encodable) -> HTTPResponse {
        HTTPResponse(status: status, header: [("Content-Type", "application/json")], content: .data((try? JSONEncoder().encode(w)) ?? Data()))
    }

    private func problem(_ status: Int, _ code: String, _ detail: String, detailCode: String? = nil) -> HTTPResponse {
        var o: [String: JSONValue] = ["type": "about:blank", "title": .text(code), "status": .whole(status), "code": .text(code),
                                      "detail": .text(detail)]
        if let detailCode { o["detail_code"] = .text(detailCode) }
        let w = JSONValue.object(o)
        return HTTPResponse(status: status, header: [("Content-Type", "application/problem+json")], content: .data(w.data()))
    }
}

/// SSE of a server 1.0: event types and data in v1 names (each write is one whole event or a comment).
struct V1EventWriter: StreamWriter {
    let inner: any StreamWriter
    var peerGone: Bool { inner.peerGone }

    func writeFile(_ data: Data) -> Bool {
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n").map { z -> String in
            if z.hasPrefix("event: ") { return "event: " + LegacyV1.wireValue(String(z.dropFirst(7))) }
            if z.hasPrefix("data: "), let v = try? JSONValue.readInto(Data(z.dropFirst(6).utf8)) {
                return "data: " + String(decoding: LegacyV1.toV1(v).data(), as: UTF8.self)
            }
            return z
        }
        return inner.writeFile(Data(lines.joined(separator: "\n").utf8))
    }
}

/// Another client that controls via the server.
struct RemoteController {
    let server: MockLibrary
    var client: LibraryClient { LibraryClient(address: server.address, fingerprint: server.fingerprint, token: MockLibrary.controlToken) }

    /// Status code of the answer (202 delivered, 409 device not reachable).
    func sendMessage(_ command: JSONValue, path: String = "commands") async -> Int {
        do {
            return try await client.sendMessage("POST", "/devices/\(MockLibrary.deviceID)/\(path)", body: command.data()).status
        } catch let f as ControlError {
            return f.status
        } catch {
            return -1
        }
    }
}

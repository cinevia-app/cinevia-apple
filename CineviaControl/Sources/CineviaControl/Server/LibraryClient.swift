import CineviaProtocol
import Foundation

/// HTTP to the media library server per protocol/openapi.yaml, with a pinned certificate.
/// Without a fingerprint the first one seen is remembered (`watched`); after that only this one applies.
public struct LibraryClient: Sendable {
    /// https://host:port (without the server's /api/v2)
    public var address: String
    public var fingerprint: String?
    public var token: String?
    /// Probe or connect: also goes to a server that counts as gone (`ServerReachability`); ordinary
    /// requests are then rejected without touching the network
    public var check: Bool

    public init(address: String, fingerprint: String? = nil, token: String? = nil, check: Bool = false) {
        self.address = address.hasSuffix("/") ? String(address.dropLast()) : address
        self.fingerprint = fingerprint
        self.token = token
        self.check = check
    }

    public struct Response: Sendable {
        public var data: Data
        public var status: Int
        /// Fingerprint of the server certificate (hex), with TLS
        public var watched: String?
        /// Fingerprint of the key (SPKI, Base64), with TLS
        public var seenKey: String?

        /// Throws unless the answer came over TLS with the pinned key (or certificate). Without a pin nothing is required.
        public func requirePin(_ pin: String?) throws {
            guard let pin else { return }
            let same = KeyFingerprint.isKey(pin) ? seenKey.map { KeyFingerprint.equal(pin, $0) } : watched.map { Fingerprint.equal(pin, $0) }
            guard same == true else { throw ControlError("fingerprint", "The server uses a different key than when pairing.", status: 409) }
        }
    }

    func url(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        // Server before 2.0.0: the same request in v1 names (LegacyV1)
        let v1 = ServerProtocol.shared.isV1(address)
        let wire = v1 ? LegacyV1.v1Prefix + LegacyV1.v1Path(path) : "/api/v2" + path
        guard var k = URLComponents(string: address + wire), k.scheme == "https" || k.scheme == "http" else {
            throw ControlError("invalid_request", "Server address must be https://host:port.", status: 400)
        }
        // A pinned server only speaks TLS; without it nobody checks the key and the token would travel in the clear
        guard fingerprint == nil || k.scheme == "https" else {
            throw ControlError("fingerprint", "This server is only reached over https.", status: 409)
        }
        if !query.isEmpty { k.queryItems = v1 ? LegacyV1.queryItems(query) : query }
        guard let u = k.url else { throw ControlError("invalid_request", "Server address unreadable.", status: 400) }
        return u
    }

    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                 deadline: TimeInterval = 10) throws -> URLRequest {
        var r = URLRequest(url: try url(path, query: query), timeoutInterval: deadline)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpBody = ServerProtocol.shared.isV1(address) ? LegacyV1.requestBody(body) : body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    /// One request; a status outside 2xx becomes a `ControlError` with the server's code. On `429` it waits for
    /// `Retry-After` and retries at most twice (`RateLimit`).
    public func sendMessage(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil,
                      deadline: TimeInterval = 10) async throws -> Response {
        await resolveProtocol()
        let r = try request(method, path, query: query, body: body, deadline: deadline)
        // Server counts as gone: stay off the network until a probe gets through (no request loops during an outage)
        let reachability = ServerReachability.shared
        if !check, let st = reachability.snapshot(address), st.separated {
            reachability.refused(address)
            throw ControlError("server_unreachable", "Server not reachable: \(st.failure ?? "separated"), retrying.",
                               status: 502)
        }
        await RequestLimit.shared.count(method, path)
        let pinner = CertificatePinner(fingerprint)
        let s = URLSession(configuration: .ephemeral, delegate: pinner, delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        let (d, a): (Data, HTTPURLResponse?)
        do {
            (d, a) = try await RequestLimit.run(server: address) {
                let (d, a) = try await s.data(for: r)
                return (d, a as? HTTPURLResponse)
            }
        } catch {
            if pinner.rejected { throw ControlError("fingerprint", "The server's certificate does not match the fingerprint.", status: 409) }
            // Cancelled (search while typing: new input cancels the old request): not a connection error, the server
            // does not count as gone
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if error is URLError {
                reachability.connectionFailed(address, error)
                // It may come back as another version (update): ask again on the next request
                ServerProtocol.shared.forget(address)
            }
            let text = (error as? URLError).map { ServerReachability.text($0, address: address) } ?? error.localizedDescription
            throw ControlError("server_unreachable", "Server not reachable: \(text)", status: 502)
        }
        reachability.response(address)
        if let header = a?.value(forHTTPHeaderField: "Deprecation") {
            StaleCounter.shared.report(method, path, header: header,
                                          hint: a?.value(forHTTPHeaderField: "Link") ?? a?.value(forHTTPHeaderField: "Sunset"))
        }
        let status = a?.statusCode ?? 0
        let data = ServerProtocol.shared.isV1(address) && Self.isJSON(a) ? LegacyV1.responseBody(d) : d
        guard (200..<300).contains(status) else { throw Self.failure(data, status) }
        return Response(data: data, status: status, watched: pinner.watched, seenKey: pinner.seenKey)
    }

    static func isJSON(_ a: HTTPURLResponse?) -> Bool {
        guard let c = a?.value(forHTTPHeaderField: "Content-Type")?.lowercased() else { return false }
        return c.hasPrefix("application/json") || c.hasPrefix("application/problem+json")
    }

    /// Which protocol the server speaks, once per address: `GET /api/v2/health`; 404 there and an answer on
    /// `/api/v1` means a server before 2.0.0, then every request goes through `LegacyV1`. Unreachable: undecided,
    /// the next request asks again.
    public func resolveProtocol() async {
        guard ServerProtocol.shared.version(address) == nil else { return }
        let pinner = CertificatePinner(fingerprint)
        let s = URLSession(configuration: .ephemeral, delegate: pinner, delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        func status(_ path: String) async -> Int? {
            guard let u = URL(string: address + path) else { return nil }
            var r = URLRequest(url: u, timeoutInterval: 5)
            r.setValue("application/json", forHTTPHeaderField: "Accept")
            return ((try? await s.data(for: r))?.1 as? HTTPURLResponse)?.statusCode
        }
        guard let v2 = await status("/api/v2/health") else { return }
        if v2 == 404, let v1 = await status(LegacyV1.v1Prefix + LegacyV1.v1Path("/health")), v1 != 404 {
            ServerProtocol.shared.set(address, .v1)
            Audit.info("Server \(address) speaks protocol v1 only (before 2.0.0): requests go through LegacyV1")
        } else {
            ServerProtocol.shared.set(address, .v2)
        }
    }

    public func json<T: Decodable>(_ type: T.Type, _ method: String, _ path: String, query: [URLQueryItem] = []) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await sendMessage(method, path, query: query).data)
    }

    public func json<T: Decodable, K: Encodable>(_ type: T.Type, _ method: String, _ path: String, body: K) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await sendMessage(method, path, body: try JSONEncoder().encode(body)).data)
    }

    /// Problem+JSON of the server as a ControlError. 401/403/404/409/410/429 are kept, the rest becomes 502.
    static func failure(_ d: Data, _ status: Int) -> ControlError {
        let p = try? JSONDecoder().decode(Problem.self, from: d)
        let s = [401, 403, 404, 409, 410, 429].contains(status) ? status : 502
        let m = p?.detailCode.map { Message($0, p?.detailValues ?? [:]) }
        return ControlError(p?.code.rawValue ?? "server_error", "Server: \(p?.detail ?? "HTTP \(status)")", status: s, serverMessage: m)
    }

    // MARK: Pairing (the server shows the code, the app sends it)

    public func requestPairing(_ a: PairingRequest) async throws -> (PairingProcess, watched: String?) {
        let response = try await sendMessage("POST", "/pairing", body: try JSONEncoder().encode(a))
        return (try JSONDecoder().decode(PairingProcess.self, from: response.data), response.watched)
    }

    public func confirmPairing(_ id: String, code: String) async throws -> PairingResult {
        try await json(PairingResult.self, "POST", "/pairing/\(id)/confirm", body: PairingConfirmation(code: code))
    }

    // MARK: Events (SSE)

    /// Opens `/events` and yields the events until the connection ends or the task
    /// is cancelled. `open` comes as soon as the server answered with 200.
    public func events(types: [String], lastID: String?, open: @escaping @Sendable () -> Void = {})
        -> AsyncThrowingStream<SSEEvent, Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                do {
                    await resolveProtocol()
                    let v1 = ServerProtocol.shared.isV1(address)
                    var r = try request("GET", "/events", query: types.isEmpty ? [] : [URLQueryItem(name: "types", value: types.joined(separator: ","))],
                                        deadline: 60)
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let lastID { r.setValue(lastID, forHTTPHeaderField: "Last-Event-ID") }
                    let pinner = CertificatePinner(fingerprint)
                    let s = URLSession(configuration: .ephemeral, delegate: pinner, delegateQueue: nil)
                    defer { s.invalidateAndCancel() }
                    let (bytes, a): (URLSession.AsyncBytes, URLResponse)
                    do {
                        (bytes, a) = try await s.bytes(for: r, delegate: pinner)
                    } catch {
                        if pinner.rejected { throw ControlError("fingerprint", "The server's certificate does not match the fingerprint.", status: 409) }
                        let text = (error as? URLError).map { ServerReachability.text($0, address: address) } ?? error.localizedDescription
                        throw ControlError("server_unreachable", "Server not reachable: \(text)", status: 502)
                    }
                    let status = (a as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var d = Data()
                        for try await b in bytes where d.count < 65536 { d.append(b) }
                        throw Self.failure(d, status)
                    }
                    open()
                    var reader = SSEReader()
                    var line = Data()
                    for try await b in bytes {
                        if b == 0x0A {
                            if line.last == 0x0D { line.removeLast() }
                            if var e = reader.line(String(decoding: line, as: UTF8.self)) {
                                if v1 {
                                    e.type = LegacyV1.eventType(e.type)
                                    e.data = String(decoding: LegacyV1.responseBody(Data(e.data.utf8)), as: UTF8.self)
                                }
                                continuation.yield(e)
                            }
                            line.removeAll(keepingCapacity: true)
                        } else {
                            line.append(b)
                            if line.count > 1 << 20 { throw ControlError("server_error", "SSE line larger than 1 MiB", status: 502) }
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }
}

/// An event from the SSE stream (WHATWG): `id`, `event`, `data` (several data lines joined with \n).
public struct SSEEvent: Sendable, Equatable {
    public var id: String?
    public var type: String
    public var data: String
}

/// Line-based SSE parser per WHATWG; an empty line completes an event.
struct SSEReader {
    private var id: String?
    private var type: String?
    private var data: [String] = []

    mutating func line(_ z: String) -> SSEEvent? {
        if z.isEmpty {
            defer { id = nil; type = nil; data = [] }
            guard !data.isEmpty else { return nil }
            return SSEEvent(id: id, type: type ?? "message", data: data.joined(separator: "\n"))
        }
        if z.hasPrefix(":") { return nil }
        let parts = z.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let field = String(parts[0])
        var value = parts.count > 1 ? String(parts[1]) : ""
        if value.hasPrefix(" ") { value.removeFirst() }
        switch field {
        case "id": id = value
        case "event": type = value
        case "data": data.append(value)
        default: break
        }
        return nil
    }
}

/// Checks the server certificate against the fingerprint; without a fingerprint the first one is remembered.
/// `expected` is the key fingerprint (SHA-256 of the SPKI, Base64; this is how the protocol pins) or, older,
/// that of the certificate (hex).
public final class CertificatePinner: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    public let expected: String?
    private let lock = NSLock()
    private var _watched: String?
    private var _seenKey: String?
    private var _rejected = false

    public init(_ f: String?) { expected = f }

    /// Fingerprint of the certificate (hex)
    public var watched: String? { lock.withLock { _watched } }
    /// Fingerprint of the key (SPKI, Base64)
    public var seenKey: String? { lock.withLock { _seenKey } }
    public var rejected: Bool { lock.withLock { _rejected } }

    /// Does the certificate (DER) match the expected fingerprint? Always without an expectation.
    public static func matches(_ expected: String?, certificate asn1: Data) -> Bool {
        guard let expected else { return true }
        if KeyFingerprint.isKey(expected) {
            return KeyFingerprint.from(certificate: asn1).map { KeyFingerprint.equal(expected, $0) } ?? false
        }
        return Fingerprint.equal(expected, Fingerprint.from(asn1))
    }

    public func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        check(c, completionHandler)
    }

    /// `bytes(for:)` (SSE) asks the task delegate, not the session's.
    public func urlSession(_ s: URLSession, task: URLSessionTask, didReceive c: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        check(c, completionHandler)
    }

    private func check(_ c: URLAuthenticationChallenge,
                        _ completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard c.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = c.protectionSpace.serverTrust,
              let sheet = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let asn1 = SecCertificateCopyData(sheet) as Data
        let matches = Self.matches(expected, certificate: asn1)
        lock.withLock {
            _watched = Fingerprint.from(asn1)
            _seenKey = KeyFingerprint.from(certificate: asn1)
            _rejected = !matches
        }
        guard matches else { return completionHandler(.cancelAuthenticationChallenge, nil) }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

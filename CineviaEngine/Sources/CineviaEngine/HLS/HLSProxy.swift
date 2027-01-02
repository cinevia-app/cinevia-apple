import Foundation
import Network

/// Proxy for HLS via our own server (task Engine 52, part 2): AVPlayer loads playlists and segments
/// itself and knows neither the pinned key nor the server's self-signed certificate. An
/// `AVAssetResourceLoader` does not see the segments with HLS. So a small HTTP server here listens only on
/// 127.0.0.1 and forwards every GET request (with Range) via the app's URLSession: pinned key and
/// token in the header as with our own engine. Path and query stay the same, only scheme, host and port change;
/// the server's playlists reference relatively, so everything stays with the proxy.
public final class HLSProxy: @unchecked Sendable {
    public let target: URL
    private let header: [String: String]
    private let session: URLSession
    private let listener: NWListener
    private let queue = DispatchQueue(label: "engine.hls.proxy")
    private let lock = NSLock()
    private var _port: UInt16 = 0
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var ready: CheckedContinuation<Void, Error>?
    /// Counters (diagnostics): requests, errors, bytes
    public private(set) var requests = 0
    public private(set) var failure = 0
    public private(set) var bytes: Int64 = 0
    /// Last requests for the diagnostics if HLS fails: file name without query (it carries the access), status, bytes
    private var last: [String] = []
    var trail: String { lock.withLock { last.joined(separator: ", ") } }

    private func note(_ path: String, _ result: String) {
        let name = path.split(separator: "?").first?.split(separator: "/").last.map(String.init) ?? "?"
        lock.withLock { last.append("\(name) \(result)"); if last.count > 12 { last.removeFirst() } }
    }

    /// `target`: base of the server (scheme, host, port), e.g. `https://cinevia-pi.local:48443`
    public init(target: URL, header: [String: String], session: URLSession?) throws {
        var k = URLComponents(url: target, resolvingAgainstBaseURL: false) ?? URLComponents()
        k.path = ""; k.query = nil; k.fragment = nil
        self.target = k.url ?? target
        self.header = header
        self.session = session ?? .shared
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        p.allowLocalEndpointReuse = true
        listener = try NWListener(using: p)
    }

    deinit { listener.cancel() }

    public var port: UInt16 { lock.withLock { _port } }

    /// Starts and waits until the port is assigned
    public func start() async throws {
        listener.newConnectionHandler = { [weak self] c in self?.acceptConnection(c) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            lock.withLock { ready = c }
            listener.stateUpdateHandler = { [weak self] s in
                guard let self else { return }
                switch s {
                case .ready:
                    let port = self.listener.port?.rawValue ?? 0
                    let c = self.lock.withLock { () -> CheckedContinuation<Void, Error>? in
                        self._port = port
                        defer { self.ready = nil }
                        return self.ready
                    }
                    c?.resume()
                case .failed(let f):
                    let c = self.lock.withLock { () -> CheckedContinuation<Void, Error>? in defer { self.ready = nil }; return self.ready }
                    c?.resume(throwing: f)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        listener.cancel()
        let all = lock.withLock { () -> [NWConnection] in defer { connections = [:] }; return Array(connections.values) }
        for c in all { c.cancel() }
    }

    /// Address at the proxy for an address of the server (same path and same query)
    public func local(_ url: URL) -> URL {
        var k = URLComponents(url: url, resolvingAgainstBaseURL: true) ?? URLComponents()
        k.scheme = "http"; k.host = "127.0.0.1"; k.port = Int(port)
        return k.url ?? url
    }

    // MARK: - Connections

    private func acceptConnection(_ c: NWConnection) {
        lock.withLock { connections[ObjectIdentifier(c)] = c }
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c else { return }
            switch s {
            case .failed, .cancelled: self.lock.withLock { _ = self.connections.removeValue(forKey: ObjectIdentifier(c)) }
            default: break
            }
        }
        c.start(queue: queue)
        readFile(c, buffer: Data())
    }

    /// Read the header of a request (up to the blank line), then answer; keep-alive: then the next one
    private func readFile(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, failure in
            guard let self else { return }
            var p = buffer
            if let data { p.append(data) }
            if let end = p.range(of: Data("\r\n\r\n".utf8)) {
                let header = String(decoding: p[p.startIndex..<end.lowerBound], as: UTF8.self)
                let rest = Data(p[end.upperBound...])
                Task { await self.respond(c, header: header); self.readFile(c, buffer: rest) }
                return
            }
            if done || failure != nil || p.count > 65536 { c.cancel(); return }
            self.readFile(c, buffer: p)
        }
    }

    struct Request: Equatable {
        var method: String
        var path: String
        var range: String?
    }

    /// "GET /a/b?c HTTP/1.1" and header lines -> method, path with query, Range
    static func parse(_ header: String) -> Request? {
        let lines = header.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[1].hasPrefix("/") else { return nil }
        var range: String?
        for z in lines.dropFirst() {
            guard let d = z.firstIndex(of: ":") else { continue }
            if z[..<d].trimmingCharacters(in: .whitespaces).lowercased() == "range" {
                range = z[z.index(after: d)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return Request(method: String(parts[0]), path: String(parts[1]), range: range)
    }

    /// Address on the server for a request path; nil if it leads anywhere else. "//host/x" is a path here but an address with
    /// a host for `URL`, and the access token would go there.
    private func resolve(_ path: String) -> URL? {
        guard !path.hasPrefix("//"), !path.contains("\\"), let url = URL(string: path, relativeTo: target)?.absoluteURL,
              url.scheme == target.scheme, url.host == target.host, url.port == target.port, url.user == nil else { return nil }
        return url
    }

    private func respond(_ c: NWConnection, header: String) async {
        lock.withLock { requests += 1 }
        guard let a = Self.parse(header), a.method == "GET" || a.method == "HEAD",
              let url = resolve(a.path) else {
            sendMessage(c, status: 400, header: [:], data: Data())
            return
        }
        var r = URLRequest(url: url)
        r.httpMethod = a.method
        for (k, v) in self.header { r.setValue(v, forHTTPHeaderField: k) }
        if let range = a.range { r.setValue(range, forHTTPHeaderField: "Range") }
        let counter = PlaybackCounter.shared
        let beginning = DispatchTime.now().uptimeNanoseconds
        counter.requestBegin(0)
        do {
            let (d, response) = try await session.data(for: r)
            counter.requestEnd(requested: 0, preserved: d.count, ns: DispatchTime.now().uptimeNanoseconds - beginning)
            let h = response as? HTTPURLResponse
            var k: [String: String] = [:]
            for name in ["Content-Type", "Content-Range", "Accept-Ranges", "Cache-Control", "Retry-After"] {
                if let v = h?.value(forHTTPHeaderField: name) { k[name] = v }
            }
            lock.withLock { bytes += Int64(d.count) }
            note(a.path, "\(h?.statusCode ?? 0) \(d.count) B")
            // What the server announces (codecs, HDR, resolution): the system rejects a stream by these alone
            if a.path.contains("master.m3u8"), let v = String(decoding: d, as: UTF8.self).components(separatedBy: "\n").first(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }) {
                note("offer", String(v.dropFirst(18)))
            }
            sendMessage(c, status: h?.statusCode ?? 502, header: k, data: a.method == "HEAD" ? Data() : d, length: d.count)
        } catch {
            counter.requestEnd(requested: 0, preserved: 0, ns: DispatchTime.now().uptimeNanoseconds - beginning)
            lock.withLock { failure += 1 }
            note(a.path, "failed (\((error as NSError).domain) \((error as NSError).code))")
            sendMessage(c, status: 502, header: ["Content-Type": "text/plain"], data: Data("\(error)".utf8))
        }
    }

    private func sendMessage(_ c: NWConnection, status: Int, header: [String: String], data: Data, length: Int? = nil) {
        var t = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status).capitalized)\r\n"
        for (k, v) in header { t += "\(k): \(v)\r\n" }
        t += "Content-Length: \(length ?? data.count)\r\nConnection: keep-alive\r\n\r\n"
        var packet = Data(t.utf8)
        packet.append(data)
        c.send(content: packet, completion: .contentProcessed { _ in })
    }
}

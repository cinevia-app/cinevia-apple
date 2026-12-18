import CineviaMCP
import CineviaProtocol
import Foundation
import Network

/// Limits per request (protection against large headers and bodies, hanging connections).
public struct Limits: Sendable {
    public var header = 16 * 1024
    public var body = 1024 * 1024
    /// Open this long without a request (keep-alive), then closed.
    public var idle: TimeInterval = 30
    public var connections = 32

    public init() {}
}

/// Where a request comes from.
public struct Origin: Sendable, Equatable {
    public var address: String?
    public var loopback: Bool
    public var tls: Bool
}

/// An HTTP/1.1 connection over NWConnection: requests one after another (keep-alive), bodies only with Content-Length
/// (no chunked upload), answers with Content-Length or as a chunked stream (SSE).
final class HTTPConnection: @unchecked Sendable {
    typealias Handler = @Sendable (HTTPRequest, Origin) async -> HTTPResponse

    private let connection: NWConnection
    private let waitQueue: DispatchQueue
    private let limits: Limits
    private let editor: Handler
    private let onEnd: @Sendable () -> Void
    private var buffer = Data()
    private var isBusy = false
    private var idleTimer: DispatchWorkItem?
    private let lock = NSLock()
    private var _closed = false
    let origin: Origin

    init(_ v: NWConnection, tls: Bool, limits: Limits, waitQueue: DispatchQueue,
         editor: @escaping Handler, onEnd: @escaping @Sendable () -> Void) {
        connection = v
        self.limits = limits
        self.waitQueue = waitQueue
        self.editor = editor
        self.onEnd = onEnd
        origin = Self.origin(v.endpoint, tls: tls)
    }

    var closed: Bool { lock.withLock { _closed } }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.closeHandle()
            default: break
            }
        }
        connection.start(queue: waitQueue)
        scheduleIdleTimeout()
        readInto()
    }

    func closeHandle() {
        let was = lock.withLock {
            let w = _closed
            _closed = true
            return w
        }
        guard !was else { return }
        idleTimer?.cancel()
        connection.cancel()
        onEnd()
    }

    private func scheduleIdleTimeout() {
        idleTimer?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.isBusy else { return }
            self.closeHandle()
        }
        idleTimer = w
        waitQueue.asyncAfter(deadline: .now() + limits.idle, execute: w)
    }

    private func readInto() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, failure in
            guard let self else { return }
            if let data, !data.isEmpty { self.buffer.append(data) }
            if failure != nil || (done && (data?.isEmpty ?? true)) {
                if !self.isBusy { self.closeHandle() }
                return
            }
            self.attempts()
        }
    }

    /// Runs on `waitQueue`.
    private func attempts() {
        guard !isBusy, !closed else { return }
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > limits.header { return failure(431, "header_too_large", "Headers larger than \(limits.header) bytes") }
            return readInto()
        }
        if end.lowerBound > limits.header { return failure(431, "header_too_large", "Headers larger than \(limits.header) bytes") }
        guard let headerText = String(data: buffer[buffer.startIndex..<end.lowerBound], encoding: .utf8) else {
            return failure(400, "header_unreadable", "Headers are not UTF-8")
        }
        var lines = headerText.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { return failure(400, "request_unreadable", "Request line unreadable") }
        var header: [String: String] = [:]
        for z in lines {
            guard let d = z.firstIndex(of: ":") else { return failure(400, "header_unreadable", "Header line without colon") }
            let name = z[..<d].trimmingCharacters(in: .whitespaces).lowercased()
            let value = z[z.index(after: d)...].trimmingCharacters(in: .whitespaces)
            // Merge duplicate headers as in RFC 9110; a duplicate Host is an error (rebinding tricks).
            if let old = header[name] {
                if name == "host" || name == "content-length" || name == "authorization" {
                    return failure(400, "duplicate_header", "\(name) duplicated")
                }
                header[name] = old + ", " + value
            } else {
                header[name] = value
            }
        }
        if header["transfer-encoding"] != nil {
            return failure(501, "chunked_not_supported", "Body only with Content-Length")
        }
        let length = Int(header["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return failure(400, "invalid_length", "Content-Length invalid") }
        guard length <= limits.body else { return failure(413, "body_too_large", "Body larger than \(limits.body) bytes") }
        let bodyStart = end.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return readInto() }
        let body = buffer.subdata(in: bodyStart..<(bodyStart + length))
        buffer = buffer.subdata(in: (bodyStart + length)..<buffer.endIndex)
        let request = HTTPRequest(method: String(start[0]), path: String(start[1]), header: header, body: body)
        let closeAfterwards = header["connection"]?.lowercased().contains("close") == true || start[2] == "HTTP/1.0"
        isBusy = true
        idleTimer?.cancel()
        let editor = self.editor
        let origin = self.origin
        Task {
            let response = await editor(request, origin)
            await self.sendMessage(response, method: request.method, closeNow: closeAfterwards)
        }
    }

    private func failure(_ status: Int, _ code: String, _ text: String) {
        let w: JSONValue = ["type": "about:blank", "title": .text(Self.statustext(status)), "status": .whole(status),
                           "code": .text(code), "detail": .text(text)]
        let a = HTTPResponse(status: status, header: [("Content-Type", "application/problem+json")], content: .data(w.data()))
        isBusy = true
        Task { await self.sendMessage(a, method: "GET", closeNow: true) }
    }

    private func sendMessage(_ a: HTTPResponse, method: String, closeNow: Bool) async {
        var header = "HTTP/1.1 \(a.status) \(Self.statustext(a.status))\r\n"
        var names = Set<String>()
        for (n, w) in a.header {
            names.insert(n.lowercased())
            header += "\(n): \(w)\r\n"
        }
        if !names.contains("cache-control") { header += "Cache-Control: no-store\r\n" }
        // Pages already bring it in `ControlPage.header` (run AQ: twice on tvOS)
        if !names.contains("x-content-type-options") { header += "X-Content-Type-Options: nosniff\r\n" }
        switch a.content {
        case .data(let d):
            header += "Content-Length: \(d.count)\r\n"
            header += closeNow ? "Connection: close\r\n\r\n" : "Connection: keep-alive\r\n\r\n"
            var everything = Data(header.utf8)
            if method != "HEAD" { everything.append(d) }
            await writeAndWait(everything)
            if closeNow { return await closeGracefully() }
            waitQueue.async {
                self.isBusy = false
                self.scheduleIdleTimeout()
                self.attempts()
            }
        case .stream(let generator):
            header += "Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            await writeAndWait(Data(header.utf8))
            let writer = ChunkWriter(connection: self)
            await generator(writer)
            await writeAndWait(Data("0\r\n\r\n".utf8))
            await closeGracefully()
        }
    }

    /// After the last answer of a connection with "Connection: close": send the end of the stream (FIN or TLS close_notify
    /// after the data) and wait until the client closes on its side (it has then read everything), at most `trailingS`.
    /// Finding iPad 6: `cancel()` right after `.contentProcessed` cut off the end of a 133 KB answer over TLS on Wi-Fi
    /// (IncompleteRead, 2940 bytes missing); `.contentProcessed` only means "handed to the stack".
    static let trailingS = 3.0
    private var trailingDeadline: DispatchWorkItem?

    private func closeGracefully() async {
        guard !closed else { return }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in k.resume() })
        }
        waitQueue.async {
            let deadline = DispatchWorkItem { self.closeHandle() }
            self.trailingDeadline = deadline
            self.waitQueue.asyncAfter(deadline: .now() + Self.trailingS, execute: deadline)
            self.readTrailing()
        }
    }

    /// Runs on `waitQueue`: reads and discards until the client closes
    private func readTrailing() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, failure in
            guard let self else { return }
            if failure != nil || done || data?.isEmpty != false {
                self.trailingDeadline?.cancel()
                self.closeHandle()
            } else {
                self.readTrailing()
            }
        }
    }

    func writeAndWait(_ d: Data) async {
        guard !closed else { return }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            connection.send(content: d, completion: .contentProcessed { [weak self] f in
                if f != nil { self?.closeHandle() }
                k.resume()
            })
        }
    }

    /// Without waiting (for the core's synchronous stream writer). Errors close the connection.
    func writeFile(_ d: Data) -> Bool {
        guard !closed else { return false }
        connection.send(content: d, completion: .contentProcessed { [weak self] f in
            if f != nil { self?.closeHandle() }
        })
        return !closed
    }

    static func origin(_ e: NWEndpoint, tls: Bool) -> Origin {
        guard case .hostPort(let host, _) = e else { return Origin(address: nil, loopback: false, tls: tls) }
        switch host {
        case .ipv4(let a): return Origin(address: "\(a)", loopback: a.isLoopback, tls: tls)
        case .ipv6(let a):
            if let v4 = a.asIPv4 { return Origin(address: "\(v4)", loopback: v4.isLoopback, tls: tls) }
            return Origin(address: "\(a)", loopback: a.isLoopback, tls: tls)
        case .name(let n, _): return Origin(address: n, loopback: false, tls: tls)
        @unknown default: return Origin(address: nil, loopback: false, tls: tls)
        }
    }

    static func statustext(_ s: Int) -> String {
        switch s {
        case 200: "OK"
        case 201: "Created"
        case 202: "Accepted"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 406: "Not Acceptable"
        case 409: "Conflict"
        case 410: "Gone"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 422: "Unprocessable Content"
        case 429: "Too Many Requests"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 503: "Service Unavailable"
        default: "Status"
        }
    }
}

/// Writes SSE frames as HTTP chunks.
struct ChunkWriter: StreamWriter {
    let connection: HTTPConnection

    func writeFile(_ data: Data) -> Bool {
        guard !data.isEmpty else { return !connection.closed }
        var d = Data((String(data.count, radix: 16) + "\r\n").utf8)
        d.append(data)
        d.append(Data("\r\n".utf8))
        return connection.writeFile(d)
    }
}

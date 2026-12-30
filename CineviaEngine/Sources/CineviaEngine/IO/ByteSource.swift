import Foundation

/// Source from which the engine reads byte ranges: a local file or HTTP with a Range header.
/// The demuxer reads only through this protocol; it knows nothing about files or the network.
public protocol ByteSource: Sendable {
    /// Total length in bytes, `nil` if unknown.
    func length() async throws -> Int64?
    /// Reads up to `count` bytes from `offset`. Fewer bytes only at the end of the source, empty past the end.
    func read(at offset: Int64, count: Int) async throws -> Data
    /// Short description for display and log.
    var description: String { get }
    /// Sits behind a network (HTTP): larger blocks and read-ahead. Also for files in an image via HTTP.
    var isRemote: Bool { get }
}

public extension ByteSource {
    var isRemote: Bool { false }
}

public enum ByteSourceError: Error, CustomStringConvertible, Sendable {
    case cannotOpen(String, Int32)
    case readFailed(Int32)
    /// `code`: `detail_code` (otherwise `code`) of a problem response from the server, e.g. `file_missing` for 404
    case http(status: Int, url: URL, code: String? = nil)
    case rangeNotSupported(URL)
    case invalidResponse(URL)

    public var description: String {
        switch self {
        case let .cannotOpen(path, err): "File cannot be opened: \(path) (errno \(err))"
        case let .readFailed(err): "Read error (errno \(err))"
        case let .http(status, url, code): "HTTP \(status)\(code.map { " (\($0))" } ?? "") for \(Self.shown(url))"
        case let .rangeNotSupported(url): "Server does not deliver partial ranges (Range): \(Self.shown(url))"
        case let .invalidResponse(url): "Unexpected response from \(Self.shown(url))"
        }
    }

    /// Without query and login: a stream address carries its access there, and this text ends up on screen and in the log.
    static func shown(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url.path }
        c.query = nil
        c.user = nil
        c.password = nil
        return c.string ?? url.path
    }
}

// MARK: - Local file

/// Reads with `pread` so that parallel reads are possible without a shared file pointer.
public final class FileByteSource: ByteSource, @unchecked Sendable {
    private let fd: Int32
    private let size: Int64
    public let url: URL

    public init(url: URL) throws {
        self.url = url
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw ByteSourceError.cannotOpen(url.path, errno) }
        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let e = errno
            close(fd)
            throw ByteSourceError.cannotOpen(url.path, e)
        }
        self.fd = fd
        self.size = Int64(st.st_size)
    }

    deinit { close(fd) }

    public var description: String { url.lastPathComponent }

    public func length() async throws -> Int64? { size }

    public func read(at offset: Int64, count: Int) async throws -> Data {
        guard offset < size, count > 0 else { return Data() }
        let n = Int(min(Int64(count), size - offset))
        var data = Data(count: n)
        let got = data.withUnsafeMutableBytes { buf -> Int in
            var done = 0
            while done < n {
                let r = pread(fd, buf.baseAddress! + done, n - done, off_t(offset) + off_t(done))
                if r < 0 { if errno == EINTR { continue }; return -1 }
                if r == 0 { break }
                done += r
            }
            return done
        }
        if got < 0 { throw ByteSourceError.readFailed(errno) }
        if got < n { data.removeSubrange(got..<n) }
        return data
    }
}

// MARK: - HTTP with Range

/// Reads byte ranges via `Range: bytes=a-b`. Expects 206; a server that ignores Range (200)
/// is rejected instead of silently loading the whole file.
public final class HTTPByteSource: ByteSource, @unchecked Sendable {
    public var isRemote: Bool { true }
    public let url: URL
    private let session: URLSession
    private let headers: [String: String]
    private let lock = NSLock()
    private var knownLength: Int64?
    private var lengthChecked = false

    public init(url: URL, headers: [String: String] = [:], session: URLSession = .shared) {
        self.url = url
        self.headers = headers
        self.session = session
    }

    public var description: String { url.host.map { "\($0): \(url.lastPathComponent)" } ?? url.absoluteString }

    public func length() async throws -> Int64? {
        if let l = lock.withLock({ lengthChecked ? knownLength : nil }) { return l }
        if lock.withLock({ lengthChecked }) { return nil }
        // Request one byte: Content-Range delivers the total length.
        _ = try await read(at: 0, count: 1)
        return lock.withLock { knownLength }
    }

    public func read(at offset: Int64, count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        if let total = lock.withLock({ knownLength }), offset >= total { return Data() }
        // File in motion (503 file_moving): after Retry-After the same range again, with its own deadline
        // (`FileMotion`); after that the same id delivers again or a 404 comes (final).
        let url = url
        return try await FileMotion.shared.waitFor(method: FileMotion.method(url), file: FileMotion.fileID(url), givenUp: { _ in
            ByteSourceError.http(status: 503, url: url, code: FileInMotion.code)
        }) {
            try await readReconnecting(at: offset, count: count)
        }
    }

    private func readReconnecting(at offset: Int64, count: Int) async throws -> Data {
        // Server gone (restart, network): re-request the same range with backoff, up to the deadline (NetzWiederverbindung).
        // The feeder waits meanwhile, the engine buffers; afterwards it continues at the same position.
        let network = NetworkReconnect.shared
        var earliest: Double?
        var attempt = 0
        while true {
            do {
                let d = try await readOnce(at: offset, count: count, deadline: earliest == nil ? nil : network.requestDeadline)
                if earliest != nil { network.reconnected(url) }
                return d
            } catch let f where NetworkReconnect.temporary(f) {
                // Without the time in the background (`NetworkReconnect.setAway`)
                let now = network.activeTime
                if earliest == nil { earliest = now }
                let rest = network.deadline - (now - earliest!)
                guard rest > 0 else {
                    network.givenUp(url, f)
                    throw f
                }
                let waitFor = min(network.distance(attempt), rest)
                network.attempt(url, f, number: attempt + 1, waitFor: waitFor)
                attempt += 1
                try await Task.sleep(for: .seconds(waitFor))
            }
        }
    }

    private func readOnce(at offset: Int64, count: Int, deadline: TimeInterval?) async throws -> Data {
        var request = URLRequest(url: url)
        if let deadline { request.timeoutInterval = deadline }
        request.setValue("bytes=\(offset)-\(offset + Int64(count) - 1)", forHTTPHeaderField: "Range")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        // Playback metrics: requested, received, outstanding, duration (`PlaybackCounter`)
        let counter = PlaybackCounter.shared
        counter.requestBegin(count)
        let beginning = DispatchTime.now().uptimeNanoseconds
        var preserved = 0
        defer { counter.requestEnd(requested: count, preserved: preserved, ns: DispatchTime.now().uptimeNanoseconds - beginning) }
        let (data, response) = try await session.data(for: request)
        preserved = data.count
        guard let http = response as? HTTPURLResponse else { throw ByteSourceError.invalidResponse(url) }
        switch http.statusCode {
        case 206:
            if let cr = http.value(forHTTPHeaderField: "Content-Range"), let total = Self.totalLength(contentRange: cr) {
                lock.withLock { knownLength = total; lengthChecked = true }
            } else {
                lock.withLock { lengthChecked = true }
            }
            return data.count > count ? data.prefix(count) : data
        case 416:
            return Data()
        case 200:
            throw ByteSourceError.rangeNotSupported(url)
        default:
            // No new attempt on 404 (file_missing): the app shows the reason. 502/503/504 count as temporary;
            // 503 file_moving waits out the server's time (`FileMotion`).
            if let b = FileInMotion.off(status: http.statusCode, header: http.allHeaderFields, data: data) { throw b }
            throw ByteSourceError.http(status: http.statusCode, url: url, code: Self.problemCode(data))
        }
    }

    /// `detail_code` or `code` from application/problem+json (short, only the first 4 KiB)
    static func problemCode(_ data: Data) -> String? {
        guard !data.isEmpty, data.count < 4096,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let c = (o["detail_code"] as? String) ?? (o["code"] as? String)
        return c.flatMap { $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } && $0.count <= 64 ? $0 : nil }
    }

    /// "bytes 0-0/12345" -> 12345, "bytes 0-0/*" -> nil
    static func totalLength(contentRange: String) -> Int64? {
        guard let slash = contentRange.lastIndex(of: "/") else { return nil }
        return Int64(contentRange[contentRange.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }
}

public enum ByteSources {
    /// File URL -> local source, otherwise HTTP(S).
    public static func make(for url: URL, headers: [String: String] = [:], session: URLSession? = nil) throws -> any ByteSource {
        if url.isFileURL { return try FileByteSource(url: url) }
        return HTTPByteSource(url: url, headers: headers, session: session ?? .shared)
    }
}

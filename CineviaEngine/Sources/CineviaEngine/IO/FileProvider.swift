import Foundation

/// Access to a directory structure (BDMV), local or via HTTP.
/// Paths are relative to the root and use "/" ("BDMV/PLAYLIST/00800.mpls").
public protocol FileProvider: Sendable {
    func source(_ path: String) throws -> any ByteSource
    /// File names in a folder
    func list(_ directory: String) async throws -> [String]
    /// Whole (small) file; nil if it does not exist. Other errors (network, permissions) are thrown.
    /// For HTTP a single GET without Range: every round trip counts when the server is far away.
    func contents(of path: String) async throws -> Data?
    var description: String { get }
}

public enum FileProviderError: Error, CustomStringConvertible, Sendable {
    case notFound(String)
    case tooLarge(String, Int)
    public var description: String {
        switch self {
        case let .notFound(p): "File missing: \(p)"
        case let .tooLarge(p, n): "File too large for reading completely: \(p) (\(n) bytes)"
        }
    }
}

public extension FileProvider {
    /// Upper limit for contents(of:): MPLS/CLPI/index.bdmv are small, a CLPI rarely over 1 MB.
    static var contentsLimit: Int { 32 << 20 }

    func readAll(_ path: String) async throws -> Data {
        guard let d = try await contents(of: path) else { throw FileProviderError.notFound(path) }
        return d
    }
}

public struct LocalFileProvider: FileProvider {
    public let root: URL
    public init(root: URL) { self.root = root }
    public var description: String { root.path }

    public func source(_ path: String) throws -> any ByteSource {
        try FileByteSource(url: root.appendingPathComponent(path))
    }

    public func list(_ directory: String) async throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(directory).path).sorted()
    }

    public func contents(of path: String) async throws -> Data? {
        let url = root.appendingPathComponent(path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size <= Self.contentsLimit else { throw FileProviderError.tooLarge(path, size) }
        return try Data(contentsOf: url)
    }
}

/// HTTP variant. Folder listing: GET on "<folder>/" returns a JSON array of the names
/// (agreement with scripts/range-server.py; the server protocol follows later).
public struct HTTPFileProvider: FileProvider {
    public let root: URL
    public let headers: [String: String]
    public let session: URLSession
    public init(root: URL, headers: [String: String] = [:], session: URLSession = .shared) {
        self.root = root.absoluteString.hasSuffix("/") ? root : root.appendingPathComponent("")
        self.headers = headers
        self.session = session
    }
    public var description: String { root.absoluteString }

    public func source(_ path: String) throws -> any ByteSource {
        HTTPByteSource(url: root.appendingPathComponent(path), headers: headers, session: session)
    }

    public func list(_ directory: String) async throws -> [String] {
        var request = URLRequest(url: root.appendingPathComponent(directory).appendingPathComponent(""))
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ByteSourceError.invalidResponse(request.url!)
        }
        return (try JSONDecoder().decode([String].self, from: data)).sorted()
    }

    public func contents(of path: String) async throws -> Data? {
        var request = URLRequest(url: root.appendingPathComponent(path))
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ByteSourceError.invalidResponse(request.url!) }
        switch http.statusCode {
        case 200: break
        case 404, 410: return nil
        default: throw ByteSourceError.http(status: http.statusCode, url: request.url!)
        }
        guard data.count <= Self.contentsLimit else { throw FileProviderError.tooLarge(path, data.count) }
        return data
    }
}

/// Files of an image via the server: `GET /files/{id}/content/{inner_path}` (extension `disc_image_content`),
/// the inner path as one URL-encoded segment ("BDMV%2FSTREAM%2F00800.m2ts"). `root` ends in ".../inhalt/".
/// Folder listing: a path with "/" at the end returns `DiscImageFolder` `{"path", "items": [{"name", "directory", "size"}]}`
/// (server protocol, disc image content); a bare JSON array of the names (older agreement as with
/// `HTTPFileProvider`) is still understood. The server names the route in `/server` as extension `disc_image_content`.
public struct ContentFileProvider: FileProvider {
    public let root: URL
    public let headers: [String: String]
    public let session: URLSession
    public init(root: URL, headers: [String: String] = [:], session: URLSession = .shared) {
        self.root = root.absoluteString.hasSuffix("/") ? root : URL(string: root.absoluteString + "/")!
        self.headers = headers
        self.session = session
    }
    public var description: String { root.absoluteString }

    static let segment = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))

    func url(_ inner: String) -> URL {
        URL(string: root.absoluteString + (inner.addingPercentEncoding(withAllowedCharacters: Self.segment) ?? inner))!
    }

    public func source(_ path: String) throws -> any ByteSource {
        HTTPByteSource(url: url(path), headers: headers, session: session)
    }

    public func list(_ directory: String) async throws -> [String] {
        var request = URLRequest(url: url(directory.hasSuffix("/") ? directory : directory + "/"))
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let data = try await fetch(request)
        return try Self.names(data)
    }

    /// A response with 200; `503 file_moving` waits out the server's time (`FileMotion`), any other status
    /// becomes `ByteSourceError.http`
    private func fetch(_ request: URLRequest) async throws -> Data {
        let url = request.url!, session = session
        return try await FileMotion.shared.waitFor(method: FileMotion.method(url), file: FileMotion.fileID(url), givenUp: { _ in
            ByteSourceError.http(status: 503, url: url, code: FileInMotion.code)
        }) {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ByteSourceError.invalidResponse(url) }
            if let b = FileInMotion.off(status: http.statusCode, header: http.allHeaderFields, data: data) { throw b }
            guard http.statusCode == 200 else {
                throw ByteSourceError.http(status: http.statusCode, url: url, code: HTTPByteSource.problemCode(data))
            }
            return data
        }
    }

    /// Response of GET .../content/<folder>/ (folder with "/" at the end, as `LocalFileProvider` does not name them: without)
    struct DiscImageFolder: Decodable {
        struct Entry: Decodable { var name: String; var directory: Bool? }
        var items: [Entry]
    }

    static func names(_ data: Data) throws -> [String] {
        if let o = try? JSONDecoder().decode(DiscImageFolder.self, from: data) { return o.items.map(\.name).sorted() }
        return try JSONDecoder().decode([String].self, from: data).sorted()
    }

    public func contents(of path: String) async throws -> Data? {
        var request = URLRequest(url: url(path))
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let data: Data
        do {
            data = try await fetch(request)
        } catch let ByteSourceError.http(status, _, _) where status == 404 || status == 410 {
            return nil
        }
        guard data.count <= Self.contentsLimit else { throw FileProviderError.tooLarge(path, data.count) }
        return data
    }
}

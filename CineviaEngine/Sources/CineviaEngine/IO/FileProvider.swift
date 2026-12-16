import Foundation

/// Zugriff auf eine Verzeichnisstruktur (BDMV), lokal oder per HTTP.
/// Pfade sind relativ zur Wurzel und benutzen "/" ("BDMV/PLAYLIST/00800.mpls").
public protocol FileProvider: Sendable {
    func source(_ path: String) throws -> any ByteSource
    /// Dateinamen in einem Ordner
    func list(_ directory: String) async throws -> [String]
    /// Ganze (kleine) Datei; nil, wenn es sie nicht gibt. Andere Fehler (Netz, Rechte) werden geworfen.
    /// Bei HTTP ein einziger GET ohne Range: jede Rundreise zaehlt, wenn der Server weit weg ist.
    func contents(of path: String) async throws -> Data?
    var description: String { get }
}

public enum FileProviderError: Error, CustomStringConvertible, Sendable {
    case notFound(String)
    case tooLarge(String, Int)
    public var description: String {
        switch self {
        case let .notFound(p): "Datei fehlt: \(p)"
        case let .tooLarge(p, n): "Datei zu gross fuer vollstaendiges Lesen: \(p) (\(n) Byte)"
        }
    }
}

public extension FileProvider {
    /// Obergrenze fuer contents(of:): MPLS/CLPI/index.bdmv sind klein, eine CLPI selten ueber 1 MB.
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

/// HTTP-Variante. Ordnerliste: GET auf "<ordner>/" liefert ein JSON-Array der Namen
/// (Vereinbarung mit werkzeuge/range-server.py; das Server-Protokoll in `filmhort` folgt spaeter).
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

/// Dateien eines Abbilds ueber den Server: `GET /dateien/{id}/inhalt/{innerer_pfad}` (Erweiterung `abbild_inhalt`),
/// der innere Pfad als ein URL-kodiertes Segment ("BDMV%2FSTREAM%2F00800.m2ts"). `root` endet auf ".../inhalt/".
/// Ordnerliste: Pfad mit "/" am Ende liefert `AbbildOrdner` `{"pfad", "eintraege": [{"name", "verzeichnis", "groesse"}]}`
/// (docs/server.md, Abschnitt Abbild-Inhalt); ein blosses JSON-Array der Namen (aeltere Vereinbarung wie bei
/// `HTTPFileProvider`) wird weiter verstanden. Der Server nennt den Weg in `/server` als Erweiterung `abbild_inhalt`.
public struct InhaltFileProvider: FileProvider {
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
        let data = try await holen(request)
        return try Self.namen(data)
    }

    /// Eine Antwort mit 200; `503 datei_in_bewegung` wartet die Zeit des Servers ab (DateiBewegung), jeder andere Status
    /// wird `ByteSourceError.http`
    private func holen(_ request: URLRequest) async throws -> Data {
        let url = request.url!, session = session
        return try await DateiBewegung.geteilt.warte(weg: DateiBewegung.weg(url), datei: DateiBewegung.dateiID(url), aufgegeben: { _ in
            ByteSourceError.http(status: 503, url: url, code: DateiInBewegung.code)
        }) {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ByteSourceError.invalidResponse(url) }
            if let b = DateiInBewegung.aus(status: http.statusCode, kopf: http.allHeaderFields, daten: data) { throw b }
            guard http.statusCode == 200 else {
                throw ByteSourceError.http(status: http.statusCode, url: url, code: HTTPByteSource.problemCode(data))
            }
            return data
        }
    }

    /// Antwort von GET .../inhalt/<ordner>/ (Ordner mit "/" am Ende, wie `LocalFileProvider` sie nicht nennt: ohne)
    struct AbbildOrdner: Decodable {
        struct Eintrag: Decodable { var name: String; var verzeichnis: Bool? }
        var eintraege: [Eintrag]
    }

    static func namen(_ data: Data) throws -> [String] {
        if let o = try? JSONDecoder().decode(AbbildOrdner.self, from: data) { return o.eintraege.map(\.name).sorted() }
        return try JSONDecoder().decode([String].self, from: data).sorted()
    }

    public func contents(of path: String) async throws -> Data? {
        var request = URLRequest(url: url(path))
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let data: Data
        do {
            data = try await holen(request)
        } catch let ByteSourceError.http(status, _, _) where status == 404 || status == 410 {
            return nil
        }
        guard data.count <= Self.contentsLimit else { throw FileProviderError.tooLarge(path, data.count) }
        return data
    }
}

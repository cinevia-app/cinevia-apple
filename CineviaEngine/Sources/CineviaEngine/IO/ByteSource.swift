import Foundation

/// Quelle, aus der die Engine Bytebereiche liest: lokale Datei oder HTTP mit Range-Header.
/// Der Demuxer liest nur ueber dieses Protokoll, er weiss nichts von Dateien oder Netz.
public protocol ByteSource: Sendable {
    /// Gesamtlaenge in Bytes, `nil` wenn unbekannt.
    func length() async throws -> Int64?
    /// Liest bis zu `count` Bytes ab `offset`. Weniger Bytes nur am Ende der Quelle, leer hinter dem Ende.
    func read(at offset: Int64, count: Int) async throws -> Data
    /// Kurzbeschreibung fuer Anzeige und Protokoll.
    var description: String { get }
    /// Liegt hinter einem Netz (HTTP): groessere Bloecke und Vorauslesen. Auch fuer Dateien in einem Abbild per HTTP.
    var isRemote: Bool { get }
}

public extension ByteSource {
    var isRemote: Bool { false }
}

public enum ByteSourceError: Error, CustomStringConvertible, Sendable {
    case cannotOpen(String, Int32)
    case readFailed(Int32)
    /// `code`: `detail_code` (sonst `code`) einer Problem-Antwort des Servers, etwa `datei_fehlt` bei 404
    case http(status: Int, url: URL, code: String? = nil)
    case rangeNotSupported(URL)
    case invalidResponse(URL)

    public var description: String {
        switch self {
        case let .cannotOpen(path, err): "Datei laesst sich nicht oeffnen: \(path) (errno \(err))"
        case let .readFailed(err): "Lesefehler (errno \(err))"
        case let .http(status, url, code): "HTTP \(status)\(code.map { " (\($0))" } ?? "") fuer \(url.absoluteString)"
        case let .rangeNotSupported(url): "Server liefert keine Teilbereiche (Range): \(url.absoluteString)"
        case let .invalidResponse(url): "Unerwartete Antwort von \(url.absoluteString)"
        }
    }
}

// MARK: - Lokale Datei

/// Liest mit `pread`, damit parallele Lesezugriffe ohne gemeinsamen Dateizeiger moeglich sind.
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

// MARK: - HTTP mit Range

/// Liest Bytebereiche per `Range: bytes=a-b`. Erwartet 206; ein Server, der Range ignoriert (200),
/// wird abgelehnt, statt still die ganze Datei zu laden.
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
        // Ein Byte anfragen: Content-Range liefert die Gesamtlaenge.
        _ = try await read(at: 0, count: 1)
        return lock.withLock { knownLength }
    }

    public func read(at offset: Int64, count: Int) async throws -> Data {
        guard count > 0 else { return Data() }
        if let total = lock.withLock({ knownLength }), offset >= total { return Data() }
        // Datei in Bewegung (503 datei_in_bewegung): nach Retry-After denselben Bereich erneut, mit eigener Frist
        // (DateiBewegung); danach liefert dieselbe Kennung weiter oder es kommt 404 (endgueltig).
        let url = url
        return try await DateiBewegung.geteilt.warte(weg: DateiBewegung.weg(url), datei: DateiBewegung.dateiID(url), aufgegeben: { _ in
            ByteSourceError.http(status: 503, url: url, code: DateiInBewegung.code)
        }) {
            try await readWiederverbindend(at: offset, count: count)
        }
    }

    private func readWiederverbindend(at offset: Int64, count: Int) async throws -> Data {
        // Server weg (Neustart, Netz): denselben Bereich mit Backoff neu anfragen, bis zur Frist (NetzWiederverbindung).
        // Der Feeder wartet solange, die Engine puffert; danach geht es an derselben Stelle weiter.
        let netz = NetzWiederverbindung.geteilt
        var erster: Date?
        var versuch = 0
        while true {
            do {
                let d = try await readOnce(at: offset, count: count, frist: erster == nil ? nil : netz.anfrageFrist)
                if erster != nil { netz.wiederverbunden(url) }
                return d
            } catch let f where NetzWiederverbindung.voruebergehend(f) {
                let jetzt = Date()
                if erster == nil { erster = jetzt }
                let rest = netz.frist - jetzt.timeIntervalSince(erster!)
                guard rest > 0 else {
                    netz.aufgegeben(url, f)
                    throw f
                }
                let warten = min(netz.abstand(versuch), rest)
                netz.versuch(url, f, nummer: versuch + 1, warten: warten)
                versuch += 1
                try await Task.sleep(for: .seconds(warten))
            }
        }
    }

    private func readOnce(at offset: Int64, count: Int, frist: TimeInterval?) async throws -> Data {
        var request = URLRequest(url: url)
        if let frist { request.timeoutInterval = frist }
        request.setValue("bytes=\(offset)-\(offset + Int64(count) - 1)", forHTTPHeaderField: "Range")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        // Messwerte der Wiedergabe: angefordert, erhalten, offen, Dauer (WiedergabeZaehler)
        let zaehler = WiedergabeZaehler.geteilt
        zaehler.anfrageBeginn(count)
        let beginn = DispatchTime.now().uptimeNanoseconds
        var erhalten = 0
        defer { zaehler.anfrageEnde(angefordert: count, erhalten: erhalten, ns: DispatchTime.now().uptimeNanoseconds - beginn) }
        let (data, response) = try await session.data(for: request)
        erhalten = data.count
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
            // Kein neuer Versuch bei 404 (datei_fehlt): die App zeigt den Grund. 502/503/504 gelten als voruebergehend;
            // 503 datei_in_bewegung wartet die Zeit des Servers ab (DateiBewegung).
            if let b = DateiInBewegung.aus(status: http.statusCode, kopf: http.allHeaderFields, daten: data) { throw b }
            throw ByteSourceError.http(status: http.statusCode, url: url, code: Self.problemCode(data))
        }
    }

    /// `detail_code` bzw. `code` aus application/problem+json (kurz, nur die ersten 4 KiB)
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
    /// Datei-URL -> lokale Quelle, sonst HTTP(S).
    public static func make(for url: URL, headers: [String: String] = [:], session: URLSession? = nil) throws -> any ByteSource {
        if url.isFileURL { return try FileByteSource(url: url) }
        return HTTPByteSource(url: url, headers: headers, session: session ?? .shared)
    }
}

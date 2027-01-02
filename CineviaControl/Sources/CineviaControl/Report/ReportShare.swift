import CineviaMCP
import Foundation
import Network

/// Hands files to a phone in the same network: tvOS can neither share nor store them. The address contains a random part that
/// nobody can guess and that only the QR code on the TV shows; everything else is answered with 404. Only GET, only these files,
/// and only while the page is open.
public final class ReportShare: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "report-share")
    private let lock = NSLock()
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]
    let secret: String
    private let paths: [String: ReportFile]

    /// `page`: the start page, which links the files by their name
    public init(files: [ReportFile], page: String) throws {
        let secret = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        self.secret = secret
        var p = ["/\(secret)/": ReportFile(name: "", type: "text/html; charset=utf-8", data: Data(page.utf8))]
        for f in files { p["/\(secret)/\(f.name)"] = f }
        paths = p
        listener = try NWListener(using: .tcp)
    }

    /// Address for the QR code; nil if this device has none in the local network or the port did not open
    public func start() async -> URL? {
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        let port: UInt16? = await withCheckedContinuation { k in
            let once = NSLock()
            nonisolated(unsafe) var done = false
            listener.stateUpdateHandler = { [listener] s in
                let result: UInt16??
                switch s {
                case .ready: result = .some(listener.port?.rawValue)
                case .failed, .cancelled: result = .some(nil)
                default: result = nil
                }
                guard let result, once.withLock({ if done { return false }; done = true; return true }) else { return }
                k.resume(returning: result)
            }
            listener.start(queue: queue)
        }
        guard let port, let host = Self.host(NetworkInfo.lanAddresses()) else { stop(); return nil }
        return URL(string: "http://\(host):\(port)/\(secret)/")
    }

    public func stop() {
        listener.cancel()
        for c in lock.withLock({ Array(connections.values) }) { c.closeHandle() }
    }

    deinit { listener.cancel() }

    /// Private addresses only: a phone at home reaches nothing else, and nobody outside is to reach this
    static func host(_ all: [String]) -> String? {
        all.first { a in
            let p = a.split(separator: ".").compactMap { Int($0) }
            return p.count == 4 && (p[0] == 192 && p[1] == 168 || p[0] == 10 || p[0] == 172 && (16...31).contains(p[1]))
        }
    }

    private func accept(_ c: NWConnection) {
        var limits = Limits()
        limits.body = 0
        limits.header = 8 * 1024
        guard lock.withLock({ connections.count }) < limits.connections else { return c.cancel() }
        nonisolated(unsafe) var id: ObjectIdentifier?
        let h = HTTPConnection(c, tls: false, limits: limits, waitQueue: queue,
                               editor: { [weak self] r, _ in self?.answer(r.method, r.path) ?? HTTPResponse(status: 404) },
                               onEnd: { [weak self] in self?.lock.withLock { if let id { self?.connections[id] = nil } } })
        id = ObjectIdentifier(h)
        lock.withLock { connections[ObjectIdentifier(h)] = h }
        h.start()
    }

    func answer(_ method: String, _ path: String) -> HTTPResponse {
        guard method == "GET" || method == "HEAD" else { return HTTPResponse(status: 405) }
        let p = String(path.prefix { $0 != "?" })
        guard let f = paths[p.removingPercentEncoding ?? p] else { return HTTPResponse(status: 404) }
        var header = [("Content-Type", f.type), ("Referrer-Policy", "no-referrer"), ("X-Robots-Tag", "noindex")]
        // Pictures, PDF and web page open in the browser, the rest is saved
        if !f.name.isEmpty { header.append(("Content-Disposition", "\(Self.shown.contains(where: f.type.hasPrefix) ? "inline" : "attachment"); filename=\"\(f.name)\"")) }
        return HTTPResponse(status: 200, header: header, content: .data(f.data))
    }
    private static let shown = ["application/pdf", "image/", "text/html"]

    /// Start page: everything that can be fetched, with a sentence on what it is good for
    public static func page(title: String, intro: String, files: [(file: ReportFile, title: String, detail: String)], language: String) -> String {
        let e = ReportDocument.escape
        let links = files.map { f in
            "<a class=\"file\" href=\"\(e(f.file.name))\"><span><b>\(e(f.title))</b><small>\(e(f.detail))</small></span><small>\(f.file.data.count.formatted(.byteCount(style: .file)))</small></a>"
        }.joined()
        return """
        <!doctype html>
        <html lang="\(e(language))"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex">
        <title>\(e(title))</title><style>\(ReportDocument.style)</style></head>
        <body><main><h2>\(e(title))</h2><p class="sub">\(e(intro))</p>\(links)</main></body></html>

        """
    }
}

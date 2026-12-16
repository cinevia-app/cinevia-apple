import Foundation
import Network

/// Vermittler fuer HLS ueber den eigenen Server (Auftrag Engine 52, Teil 2): AVPlayer laedt Playlists und Segmente
/// selbst und kennt weder den festgenagelten Schluessel noch das selbst signierte Zertifikat des Servers. Ein
/// `AVAssetResourceLoader` sieht bei HLS die Segmente nicht. Darum lauscht hier ein kleiner HTTP-Server nur auf
/// 127.0.0.1 und reicht jede GET-Anfrage (mit Range) ueber die URLSession der App weiter: festgenagelter Schluessel und
/// Token im Kopf wie bei der eigenen Engine. Pfad und Abfrage bleiben gleich, nur Schema, Rechner und Port wechseln;
/// die Playlists des Servers verweisen relativ, also bleibt alles beim Vermittler.
public final class HLSVermittler: @unchecked Sendable {
    public let ziel: URL
    private let kopf: [String: String]
    private let sitzung: URLSession
    private let listener: NWListener
    private let queue = DispatchQueue(label: "engine.hls.vermittler")
    private let lock = NSLock()
    private var _port: UInt16 = 0
    private var verbindungen: [ObjectIdentifier: NWConnection] = [:]
    private var bereit: CheckedContinuation<Void, Error>?
    /// Zaehler (Diagnose): Anfragen, Fehler, Bytes
    public private(set) var anfragen = 0
    public private(set) var fehler = 0
    public private(set) var bytes: Int64 = 0

    /// `ziel`: Basis des Servers (Schema, Rechner, Port), etwa `https://cinevia-pi.local:48443`
    public init(ziel: URL, kopf: [String: String], sitzung: URLSession?) throws {
        var k = URLComponents(url: ziel, resolvingAgainstBaseURL: false) ?? URLComponents()
        k.path = ""; k.query = nil; k.fragment = nil
        self.ziel = k.url ?? ziel
        self.kopf = kopf
        self.sitzung = sitzung ?? .shared
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        p.allowLocalEndpointReuse = true
        listener = try NWListener(using: p)
    }

    deinit { listener.cancel() }

    public var port: UInt16 { lock.withLock { _port } }

    /// Startet und wartet, bis der Port vergeben ist
    public func starten() async throws {
        listener.newConnectionHandler = { [weak self] c in self?.annehmen(c) }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            lock.withLock { bereit = c }
            listener.stateUpdateHandler = { [weak self] s in
                guard let self else { return }
                switch s {
                case .ready:
                    let port = self.listener.port?.rawValue ?? 0
                    let c = self.lock.withLock { () -> CheckedContinuation<Void, Error>? in
                        self._port = port
                        defer { self.bereit = nil }
                        return self.bereit
                    }
                    c?.resume()
                case .failed(let f):
                    let c = self.lock.withLock { () -> CheckedContinuation<Void, Error>? in defer { self.bereit = nil }; return self.bereit }
                    c?.resume(throwing: f)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func beenden() {
        listener.cancel()
        let alle = lock.withLock { () -> [NWConnection] in defer { verbindungen = [:] }; return Array(verbindungen.values) }
        for c in alle { c.cancel() }
    }

    /// Adresse beim Vermittler fuer eine Adresse des Servers (gleicher Pfad und gleiche Abfrage)
    public func lokal(_ url: URL) -> URL {
        var k = URLComponents(url: url, resolvingAgainstBaseURL: true) ?? URLComponents()
        k.scheme = "http"; k.host = "127.0.0.1"; k.port = Int(port)
        return k.url ?? url
    }

    // MARK: - Verbindungen

    private func annehmen(_ c: NWConnection) {
        lock.withLock { verbindungen[ObjectIdentifier(c)] = c }
        c.stateUpdateHandler = { [weak self, weak c] s in
            guard let self, let c else { return }
            switch s {
            case .failed, .cancelled: self.lock.withLock { _ = self.verbindungen.removeValue(forKey: ObjectIdentifier(c)) }
            default: break
            }
        }
        c.start(queue: queue)
        lesen(c, puffer: Data())
    }

    /// Kopf einer Anfrage lesen (bis Leerzeile), dann beantworten; Keep-Alive: danach die naechste
    private func lesen(_ c: NWConnection, puffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] daten, _, fertig, fehler in
            guard let self else { return }
            var p = puffer
            if let daten { p.append(daten) }
            if let ende = p.range(of: Data("\r\n\r\n".utf8)) {
                let kopf = String(decoding: p[p.startIndex..<ende.lowerBound], as: UTF8.self)
                let rest = Data(p[ende.upperBound...])
                Task { await self.beantworten(c, kopf: kopf); self.lesen(c, puffer: rest) }
                return
            }
            if fertig || fehler != nil || p.count > 65536 { c.cancel(); return }
            self.lesen(c, puffer: p)
        }
    }

    struct Anfrage: Equatable {
        var methode: String
        var pfad: String
        var range: String?
    }

    /// "GET /a/b?c HTTP/1.1" und Kopfzeilen -> Methode, Pfad mit Abfrage, Range
    static func zerlege(_ kopf: String) -> Anfrage? {
        let zeilen = kopf.components(separatedBy: "\r\n")
        let teile = zeilen.first?.split(separator: " ") ?? []
        guard teile.count >= 2, teile[1].hasPrefix("/") else { return nil }
        var range: String?
        for z in zeilen.dropFirst() {
            guard let d = z.firstIndex(of: ":") else { continue }
            if z[..<d].trimmingCharacters(in: .whitespaces).lowercased() == "range" {
                range = z[z.index(after: d)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return Anfrage(methode: String(teile[0]), pfad: String(teile[1]), range: range)
    }

    private func beantworten(_ c: NWConnection, kopf: String) async {
        lock.withLock { anfragen += 1 }
        guard let a = Self.zerlege(kopf), a.methode == "GET" || a.methode == "HEAD",
              let url = URL(string: a.pfad, relativeTo: ziel)?.absoluteURL else {
            senden(c, status: 400, kopf: [:], daten: Data())
            return
        }
        var r = URLRequest(url: url)
        r.httpMethod = a.methode
        for (k, v) in self.kopf { r.setValue(v, forHTTPHeaderField: k) }
        if let range = a.range { r.setValue(range, forHTTPHeaderField: "Range") }
        let zaehler = WiedergabeZaehler.geteilt
        let beginn = DispatchTime.now().uptimeNanoseconds
        zaehler.anfrageBeginn(0)
        do {
            let (d, antwort) = try await sitzung.data(for: r)
            zaehler.anfrageEnde(angefordert: 0, erhalten: d.count, ns: DispatchTime.now().uptimeNanoseconds - beginn)
            let h = antwort as? HTTPURLResponse
            var k: [String: String] = [:]
            for name in ["Content-Type", "Content-Range", "Accept-Ranges", "Cache-Control", "Retry-After"] {
                if let v = h?.value(forHTTPHeaderField: name) { k[name] = v }
            }
            lock.withLock { bytes += Int64(d.count) }
            senden(c, status: h?.statusCode ?? 502, kopf: k, daten: a.methode == "HEAD" ? Data() : d, laenge: d.count)
        } catch {
            zaehler.anfrageEnde(angefordert: 0, erhalten: 0, ns: DispatchTime.now().uptimeNanoseconds - beginn)
            lock.withLock { fehler += 1 }
            senden(c, status: 502, kopf: ["Content-Type": "text/plain"], daten: Data("\(error)".utf8))
        }
    }

    private func senden(_ c: NWConnection, status: Int, kopf: [String: String], daten: Data, laenge: Int? = nil) {
        var t = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status).capitalized)\r\n"
        for (k, v) in kopf { t += "\(k): \(v)\r\n" }
        t += "Content-Length: \(laenge ?? daten.count)\r\nConnection: keep-alive\r\n\r\n"
        var paket = Data(t.utf8)
        paket.append(daten)
        c.send(content: paket, completion: .contentProcessed { _ in })
    }
}

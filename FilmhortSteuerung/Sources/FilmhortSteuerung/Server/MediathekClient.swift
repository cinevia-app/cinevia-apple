import FilmhortProtokoll
import Foundation

/// HTTP zum Mediathek-Server nach protokoll/openapi.yaml, mit festgenageltem Zertifikat.
/// Ohne Fingerabdruck wird der erste gesehene gemerkt (`gesehen`), danach gilt nur noch dieser.
public struct MediathekClient: Sendable {
    /// https://host:port (ohne /api/v1)
    public var adresse: String
    public var fingerabdruck: String?
    public var token: String?
    /// Probe bzw. Verbinden: geht auch an einen Server, der als getrennt gilt (`ServerErreichbarkeit`); gewoehnliche
    /// Anfragen weisen dann ohne Netz ab
    public var pruefung: Bool

    public init(adresse: String, fingerabdruck: String? = nil, token: String? = nil, pruefung: Bool = false) {
        self.adresse = adresse.hasSuffix("/") ? String(adresse.dropLast()) : adresse
        self.fingerabdruck = fingerabdruck
        self.token = token
        self.pruefung = pruefung
    }

    public struct Antwort: Sendable {
        public var daten: Data
        public var status: Int
        /// Fingerabdruck des Server-Zertifikats (hex), wenn TLS
        public var gesehen: String?
        /// Fingerabdruck des Schluessels (SPKI, Base64), wenn TLS
        public var gesehenSchluessel: String?
    }

    func url(_ pfad: String, abfrage: [URLQueryItem] = []) throws -> URL {
        guard var k = URLComponents(string: adresse + "/api/v1" + pfad), k.scheme == "https" || k.scheme == "http" else {
            throw SteuerFehler("ungueltige_anfrage", "Serveradresse muss https://host:port sein.", status: 400)
        }
        if !abfrage.isEmpty { k.queryItems = abfrage }
        guard let u = k.url else { throw SteuerFehler("ungueltige_anfrage", "Serveradresse unlesbar.", status: 400) }
        return u
    }

    func anfrage(_ methode: String, _ pfad: String, abfrage: [URLQueryItem] = [], koerper: Data? = nil,
                 frist: TimeInterval = 10) throws -> URLRequest {
        var r = URLRequest(url: try url(pfad, abfrage: abfrage), timeoutInterval: frist)
        r.httpMethod = methode
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let koerper {
            r.httpBody = koerper
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    /// Eine Anfrage; Status ausserhalb 2xx wird zu `SteuerFehler` mit dem Code des Servers. Bei `429` wartet sie
    /// `Retry-After` ab und versucht es hoechstens zweimal neu (`Anfragegrenze`).
    public func sende(_ methode: String, _ pfad: String, abfrage: [URLQueryItem] = [], koerper: Data? = nil,
                      frist: TimeInterval = 10) async throws -> Antwort {
        let r = try anfrage(methode, pfad, abfrage: abfrage, koerper: koerper, frist: frist)
        // Server gilt als weg: nicht ins Netz, bis eine Probe durchkommt (keine Anfrageschleifen waehrend eines Ausfalls)
        let erreichbarkeit = ServerErreichbarkeit.geteilt
        if !pruefung, let st = erreichbarkeit.stand(adresse), st.getrennt {
            erreichbarkeit.abgewiesen(adresse)
            throw SteuerFehler("server_nicht_erreichbar", "Server nicht erreichbar: \(st.fehler ?? "getrennt"), neuer Versuch folgt.",
                               status: 502)
        }
        await Anfragegrenze.geteilt.zaehle(methode, pfad)
        let nagel = Nagel(fingerabdruck)
        let s = URLSession(configuration: .ephemeral, delegate: nagel, delegateQueue: nil)
        defer { s.finishTasksAndInvalidate() }
        let (d, a): (Data, HTTPURLResponse?)
        do {
            (d, a) = try await Anfragegrenze.ausfuehren(server: adresse) {
                let (d, a) = try await s.data(for: r)
                return (d, a as? HTTPURLResponse)
            }
        } catch {
            if nagel.abgelehnt { throw SteuerFehler("fingerabdruck", "Zertifikat des Servers passt nicht zum Fingerabdruck.", status: 409) }
            // Abgebrochen (Suche beim Tippen: neue Eingabe bricht die alte Anfrage ab): kein Verbindungsfehler, der Server
            // gilt nicht als weg
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            if error is URLError { erreichbarkeit.verbindungsfehler(adresse, error) }
            let text = (error as? URLError).map { ServerErreichbarkeit.text($0, adresse: adresse) } ?? error.localizedDescription
            throw SteuerFehler("server_nicht_erreichbar", "Server nicht erreichbar: \(text)", status: 502)
        }
        erreichbarkeit.antwort(adresse)
        if let kopf = a?.value(forHTTPHeaderField: "Deprecation") {
            VeraltetZaehler.geteilt.melde(methode, pfad, kopf: kopf,
                                          hinweis: a?.value(forHTTPHeaderField: "Link") ?? a?.value(forHTTPHeaderField: "Sunset"))
        }
        let status = a?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.fehler(d, status) }
        return Antwort(daten: d, status: status, gesehen: nagel.gesehen, gesehenSchluessel: nagel.gesehenSchluessel)
    }

    public func json<T: Decodable>(_ typ: T.Type, _ methode: String, _ pfad: String, abfrage: [URLQueryItem] = []) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await sende(methode, pfad, abfrage: abfrage).daten)
    }

    public func json<T: Decodable, K: Encodable>(_ typ: T.Type, _ methode: String, _ pfad: String, koerper: K) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await sende(methode, pfad, koerper: try JSONEncoder().encode(koerper)).daten)
    }

    /// Problem+JSON des Servers als SteuerFehler. 401/403/404/409/410/429 bleiben erhalten, der Rest wird 502.
    static func fehler(_ d: Data, _ status: Int) -> SteuerFehler {
        let p = try? JSONDecoder().decode(Fehler.self, from: d)
        let s = [401, 403, 404, 409, 410, 429].contains(status) ? status : 502
        let m = p?.detailCode.map { Meldung($0, p?.detailWerte ?? [:]) }
        return SteuerFehler(p?.code.rawValue ?? "server_fehler", "Server: \(p?.detail ?? "HTTP \(status)")", status: s, serverMeldung: m)
    }

    // MARK: Kopplung (der Server zeigt den Code, die App sendet ihn)

    public func kopplungAnfragen(_ a: PairingAnfrage) async throws -> (PairingVorgang, gesehen: String?) {
        let antwort = try await sende("POST", "/pairing", koerper: try JSONEncoder().encode(a))
        return (try JSONDecoder().decode(PairingVorgang.self, from: antwort.daten), antwort.gesehen)
    }

    public func kopplungBestaetigen(_ id: String, code: String) async throws -> PairingErgebnis {
        try await json(PairingErgebnis.self, "POST", "/pairing/\(id)/bestaetigen", koerper: PairingBestaetigung(code: code))
    }

    // MARK: Ereignisse (SSE)

    /// Oeffnet `/ereignisse` und liefert die Ereignisse, bis die Verbindung endet oder der Task
    /// abgebrochen wird. `offen` kommt, sobald der Server mit 200 geantwortet hat.
    public func ereignisse(typen: [String], letzteID: String?, offen: @escaping @Sendable () -> Void = {})
        -> AsyncThrowingStream<SSEEreignis, Error> {
        AsyncThrowingStream { fortsetzung in
            let arbeit = Task {
                do {
                    var r = try anfrage("GET", "/ereignisse", abfrage: typen.isEmpty ? [] : [URLQueryItem(name: "typen", value: typen.joined(separator: ","))],
                                        frist: 60)
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if let letzteID { r.setValue(letzteID, forHTTPHeaderField: "Last-Event-ID") }
                    let nagel = Nagel(fingerabdruck)
                    let s = URLSession(configuration: .ephemeral, delegate: nagel, delegateQueue: nil)
                    defer { s.invalidateAndCancel() }
                    let (bytes, a): (URLSession.AsyncBytes, URLResponse)
                    do {
                        (bytes, a) = try await s.bytes(for: r, delegate: nagel)
                    } catch {
                        if nagel.abgelehnt { throw SteuerFehler("fingerabdruck", "Zertifikat des Servers passt nicht zum Fingerabdruck.", status: 409) }
                        let text = (error as? URLError).map { ServerErreichbarkeit.text($0, adresse: adresse) } ?? error.localizedDescription
                        throw SteuerFehler("server_nicht_erreichbar", "Server nicht erreichbar: \(text)", status: 502)
                    }
                    let status = (a as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var d = Data()
                        for try await b in bytes where d.count < 65536 { d.append(b) }
                        throw Self.fehler(d, status)
                    }
                    offen()
                    var leser = SSELeser()
                    var zeile = Data()
                    for try await b in bytes {
                        if b == 0x0A {
                            if zeile.last == 0x0D { zeile.removeLast() }
                            if let e = leser.zeile(String(decoding: zeile, as: UTF8.self)) { fortsetzung.yield(e) }
                            zeile.removeAll(keepingCapacity: true)
                        } else {
                            zeile.append(b)
                            if zeile.count > 1 << 20 { throw SteuerFehler("server_fehler", "SSE-Zeile groesser als 1 MiB", status: 502) }
                        }
                    }
                    fortsetzung.finish()
                } catch {
                    fortsetzung.finish(throwing: error)
                }
            }
            fortsetzung.onTermination = { _ in arbeit.cancel() }
        }
    }
}

/// Ein Ereignis aus dem SSE-Strom (WHATWG): `id`, `event`, `data` (mehrere data-Zeilen mit \n verbunden).
public struct SSEEreignis: Sendable, Equatable {
    public var id: String?
    public var typ: String
    public var daten: String
}

/// Zeilenweiser SSE-Parser nach WHATWG; eine Leerzeile schliesst ein Ereignis ab.
struct SSELeser {
    private var id: String?
    private var typ: String?
    private var daten: [String] = []

    mutating func zeile(_ z: String) -> SSEEreignis? {
        if z.isEmpty {
            defer { id = nil; typ = nil; daten = [] }
            guard !daten.isEmpty else { return nil }
            return SSEEreignis(id: id, typ: typ ?? "message", daten: daten.joined(separator: "\n"))
        }
        if z.hasPrefix(":") { return nil }
        let teile = z.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let feld = String(teile[0])
        var wert = teile.count > 1 ? String(teile[1]) : ""
        if wert.hasPrefix(" ") { wert.removeFirst() }
        switch feld {
        case "id": id = wert
        case "event": typ = wert
        case "data": daten.append(wert)
        default: break
        }
        return nil
    }
}

/// Prueft das Server-Zertifikat gegen den Fingerabdruck; ohne Fingerabdruck wird der erste gemerkt.
/// `erwartet` ist der Schluessel-Fingerabdruck (SHA-256 des SPKI, Base64; so pinnt das Protokoll) oder, aelter,
/// der des Zertifikats (hex).
public final class Nagel: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    public let erwartet: String?
    private let sperre = NSLock()
    private var _gesehen: String?
    private var _gesehenSchluessel: String?
    private var _abgelehnt = false

    public init(_ f: String?) { erwartet = f }

    /// Fingerabdruck des Zertifikats (hex)
    public var gesehen: String? { sperre.withLock { _gesehen } }
    /// Fingerabdruck des Schluessels (SPKI, Base64)
    public var gesehenSchluessel: String? { sperre.withLock { _gesehenSchluessel } }
    public var abgelehnt: Bool { sperre.withLock { _abgelehnt } }

    /// Passt das Zertifikat (DER) zum erwarteten Fingerabdruck? Ohne Erwartung immer.
    public static func passt(_ erwartet: String?, zertifikat der: Data) -> Bool {
        guard let erwartet else { return true }
        if SchluesselFingerabdruck.istSchluessel(erwartet) {
            return SchluesselFingerabdruck.von(zertifikat: der).map { SchluesselFingerabdruck.gleich(erwartet, $0) } ?? false
        }
        return Fingerabdruck.gleich(erwartet, Fingerabdruck.von(der))
    }

    public func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        pruefe(c, completionHandler)
    }

    /// `bytes(for:)` (SSE) fragt den Task-Delegaten, nicht den der Sitzung.
    public func urlSession(_ s: URLSession, task: URLSessionTask, didReceive c: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        pruefe(c, completionHandler)
    }

    private func pruefe(_ c: URLAuthenticationChallenge,
                        _ completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard c.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = c.protectionSpace.serverTrust,
              let blatt = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let der = SecCertificateCopyData(blatt) as Data
        let passt = Self.passt(erwartet, zertifikat: der)
        sperre.withLock {
            _gesehen = Fingerabdruck.von(der)
            _gesehenSchluessel = SchluesselFingerabdruck.von(zertifikat: der)
            _abgelehnt = !passt
        }
        guard passt else { return completionHandler(.cancelAuthenticationChallenge, nil) }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

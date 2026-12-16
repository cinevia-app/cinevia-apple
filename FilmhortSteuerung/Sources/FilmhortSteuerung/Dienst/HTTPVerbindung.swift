import FilmhortMCP
import FilmhortProtokoll
import Foundation
import Network

/// Grenzen je Anfrage (Schutz vor grossen Koepfen und Koerpern, haengenden Verbindungen).
public struct Grenzen: Sendable {
    public var kopf = 16 * 1024
    public var koerper = 1024 * 1024
    /// Ohne Anfrage so lange offen (Keep-Alive), danach zu.
    public var leerlauf: TimeInterval = 30
    public var verbindungen = 32

    public init() {}
}

/// Woher eine Anfrage kommt.
public struct Herkunft: Sendable, Equatable {
    public var adresse: String?
    public var loopback: Bool
    public var tls: Bool
}

/// Eine HTTP/1.1-Verbindung ueber NWConnection: Anfragen nacheinander (Keep-Alive), Koerper nur mit
/// Content-Length (kein chunked Upload), Antworten mit Content-Length oder als chunked Strom (SSE).
final class HTTPVerbindung: @unchecked Sendable {
    typealias Bearbeiter = @Sendable (HTTPAnfrage, Herkunft) async -> HTTPAntwort

    private let verbindung: NWConnection
    private let warteschlange: DispatchQueue
    private let grenzen: Grenzen
    private let bearbeiter: Bearbeiter
    private let beiEnde: @Sendable () -> Void
    private var puffer = Data()
    private var beschaeftigt = false
    private var leerlaufZeit: DispatchWorkItem?
    private let sperre = NSLock()
    private var _geschlossen = false
    let herkunft: Herkunft

    init(_ v: NWConnection, tls: Bool, grenzen: Grenzen, warteschlange: DispatchQueue,
         bearbeiter: @escaping Bearbeiter, beiEnde: @escaping @Sendable () -> Void) {
        verbindung = v
        self.grenzen = grenzen
        self.warteschlange = warteschlange
        self.bearbeiter = bearbeiter
        self.beiEnde = beiEnde
        herkunft = Self.herkunft(v.endpoint, tls: tls)
    }

    var geschlossen: Bool { sperre.withLock { _geschlossen } }

    func start() {
        verbindung.stateUpdateHandler = { [weak self] zustand in
            switch zustand {
            case .failed, .cancelled: self?.schliesse()
            default: break
            }
        }
        verbindung.start(queue: warteschlange)
        stelleLeerlauf()
        lies()
    }

    func schliesse() {
        let war = sperre.withLock {
            let w = _geschlossen
            _geschlossen = true
            return w
        }
        guard !war else { return }
        leerlaufZeit?.cancel()
        verbindung.cancel()
        beiEnde()
    }

    private func stelleLeerlauf() {
        leerlaufZeit?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.beschaeftigt else { return }
            self.schliesse()
        }
        leerlaufZeit = w
        warteschlange.asyncAfter(deadline: .now() + grenzen.leerlauf, execute: w)
    }

    private func lies() {
        verbindung.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] daten, _, fertig, fehler in
            guard let self else { return }
            if let daten, !daten.isEmpty { self.puffer.append(daten) }
            if fehler != nil || (fertig && (daten?.isEmpty ?? true)) {
                if !self.beschaeftigt { self.schliesse() }
                return
            }
            self.versuche()
        }
    }

    /// Laeuft auf `warteschlange`.
    private func versuche() {
        guard !beschaeftigt, !geschlossen else { return }
        guard let ende = puffer.range(of: Data("\r\n\r\n".utf8)) else {
            if puffer.count > grenzen.kopf { return fehler(431, "kopf_zu_gross", "Kopfzeilen groesser als \(grenzen.kopf) Byte") }
            return lies()
        }
        if ende.lowerBound > grenzen.kopf { return fehler(431, "kopf_zu_gross", "Kopfzeilen groesser als \(grenzen.kopf) Byte") }
        guard let kopfText = String(data: puffer[puffer.startIndex..<ende.lowerBound], encoding: .utf8) else {
            return fehler(400, "kopf_unlesbar", "Kopfzeilen sind kein UTF-8")
        }
        var zeilen = kopfText.components(separatedBy: "\r\n")
        let start = zeilen.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { return fehler(400, "anfrage_unlesbar", "Anfragezeile unlesbar") }
        var kopf: [String: String] = [:]
        for z in zeilen {
            guard let d = z.firstIndex(of: ":") else { return fehler(400, "kopf_unlesbar", "Kopfzeile ohne Doppelpunkt") }
            let name = z[..<d].trimmingCharacters(in: .whitespaces).lowercased()
            let wert = z[z.index(after: d)...].trimmingCharacters(in: .whitespaces)
            // Doppelte Koepfe zusammenfassen wie RFC 9110; Host doppelt ist ein Fehler (Rebinding-Tricks).
            if let alt = kopf[name] {
                if name == "host" || name == "content-length" || name == "authorization" {
                    return fehler(400, "kopf_doppelt", "\(name) doppelt")
                }
                kopf[name] = alt + ", " + wert
            } else {
                kopf[name] = wert
            }
        }
        if kopf["transfer-encoding"] != nil {
            return fehler(501, "chunked_nicht_unterstuetzt", "Koerper nur mit Content-Length")
        }
        let laenge = Int(kopf["content-length"] ?? "0") ?? -1
        guard laenge >= 0 else { return fehler(400, "laenge_ungueltig", "Content-Length ungueltig") }
        guard laenge <= grenzen.koerper else { return fehler(413, "koerper_zu_gross", "Koerper groesser als \(grenzen.koerper) Byte") }
        let koerperStart = ende.upperBound
        guard puffer.count - (koerperStart - puffer.startIndex) >= laenge else { return lies() }
        let koerper = puffer.subdata(in: koerperStart..<(koerperStart + laenge))
        puffer = puffer.subdata(in: (koerperStart + laenge)..<puffer.endIndex)
        let anfrage = HTTPAnfrage(methode: String(start[0]), pfad: String(start[1]), kopf: kopf, koerper: koerper)
        let schliessenDanach = kopf["connection"]?.lowercased().contains("close") == true || start[2] == "HTTP/1.0"
        beschaeftigt = true
        leerlaufZeit?.cancel()
        let bearbeiter = self.bearbeiter
        let herkunft = self.herkunft
        Task {
            let antwort = await bearbeiter(anfrage, herkunft)
            await self.sende(antwort, methode: anfrage.methode, schliessen: schliessenDanach)
        }
    }

    private func fehler(_ status: Int, _ code: String, _ text: String) {
        let w: JSONWert = ["type": "about:blank", "title": .text(Self.statustext(status)), "status": .ganz(status),
                           "code": .text(code), "detail": .text(text)]
        let a = HTTPAntwort(status: status, kopf: [("Content-Type", "application/problem+json")], inhalt: .daten(w.daten()))
        beschaeftigt = true
        Task { await self.sende(a, methode: "GET", schliessen: true) }
    }

    private func sende(_ a: HTTPAntwort, methode: String, schliessen: Bool) async {
        var kopf = "HTTP/1.1 \(a.status) \(Self.statustext(a.status))\r\n"
        var namen = Set<String>()
        for (n, w) in a.kopf {
            namen.insert(n.lowercased())
            kopf += "\(n): \(w)\r\n"
        }
        if !namen.contains("cache-control") { kopf += "Cache-Control: no-store\r\n" }
        // Seiten bringen es in `SteuerSeite.kopf` schon mit (Lauf AQ: auf tvOS doppelt)
        if !namen.contains("x-content-type-options") { kopf += "X-Content-Type-Options: nosniff\r\n" }
        switch a.inhalt {
        case .daten(let d):
            kopf += "Content-Length: \(d.count)\r\n"
            kopf += schliessen ? "Connection: close\r\n\r\n" : "Connection: keep-alive\r\n\r\n"
            var alles = Data(kopf.utf8)
            if methode != "HEAD" { alles.append(d) }
            await schreibeUndWarte(alles)
            if schliessen { return await sanftSchliessen() }
            warteschlange.async {
                self.beschaeftigt = false
                self.stelleLeerlauf()
                self.versuche()
            }
        case .strom(let erzeuger):
            kopf += "Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            await schreibeUndWarte(Data(kopf.utf8))
            let schreiber = Stueckschreiber(verbindung: self)
            await erzeuger(schreiber)
            await schreibeUndWarte(Data("0\r\n\r\n".utf8))
            await sanftSchliessen()
        }
    }

    /// Nach der letzten Antwort einer Verbindung mit "Connection: close": Ende des Stroms senden (FIN bzw. TLS
    /// close_notify nach den Daten) und warten, bis der Client seinerseits schliesst (er hat dann alles gelesen), hoechstens
    /// `nachlaufS`. Befund iPad 6: `cancel()` direkt nach `.contentProcessed` schnitt ueber TLS im WLAN das Ende einer
    /// 133-KB-Antwort ab (IncompleteRead, 2940 Byte fehlten); `.contentProcessed` heisst nur "an den Stapel uebergeben".
    static let nachlaufS = 3.0
    private var nachlaufFrist: DispatchWorkItem?

    private func sanftSchliessen() async {
        guard !geschlossen else { return }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            verbindung.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in k.resume() })
        }
        warteschlange.async {
            let frist = DispatchWorkItem { self.schliesse() }
            self.nachlaufFrist = frist
            self.warteschlange.asyncAfter(deadline: .now() + Self.nachlaufS, execute: frist)
            self.nachlaufLesen()
        }
    }

    /// Laeuft auf `warteschlange`: liest und verwirft, bis der Client schliesst
    private func nachlaufLesen() {
        verbindung.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] daten, _, fertig, fehler in
            guard let self else { return }
            if fehler != nil || fertig || daten?.isEmpty != false {
                self.nachlaufFrist?.cancel()
                self.schliesse()
            } else {
                self.nachlaufLesen()
            }
        }
    }

    func schreibeUndWarte(_ d: Data) async {
        guard !geschlossen else { return }
        await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
            verbindung.send(content: d, completion: .contentProcessed { [weak self] f in
                if f != nil { self?.schliesse() }
                k.resume()
            })
        }
    }

    /// Ohne Warten (fuer den synchronen StromSchreiber des Kerns). Fehler schliessen die Verbindung.
    func schreibe(_ d: Data) -> Bool {
        guard !geschlossen else { return false }
        verbindung.send(content: d, completion: .contentProcessed { [weak self] f in
            if f != nil { self?.schliesse() }
        })
        return !geschlossen
    }

    static func herkunft(_ e: NWEndpoint, tls: Bool) -> Herkunft {
        guard case .hostPort(let host, _) = e else { return Herkunft(adresse: nil, loopback: false, tls: tls) }
        switch host {
        case .ipv4(let a): return Herkunft(adresse: "\(a)", loopback: a.isLoopback, tls: tls)
        case .ipv6(let a):
            if let v4 = a.asIPv4 { return Herkunft(adresse: "\(v4)", loopback: v4.isLoopback, tls: tls) }
            return Herkunft(adresse: "\(a)", loopback: a.isLoopback, tls: tls)
        case .name(let n, _): return Herkunft(adresse: n, loopback: false, tls: tls)
        @unknown default: return Herkunft(adresse: nil, loopback: false, tls: tls)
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

/// Schreibt SSE-Rahmen als HTTP-Chunks.
struct Stueckschreiber: StromSchreiber {
    let verbindung: HTTPVerbindung

    func schreibe(_ daten: Data) -> Bool {
        guard !daten.isEmpty else { return !verbindung.geschlossen }
        var d = Data((String(daten.count, radix: 16) + "\r\n").utf8)
        d.append(daten)
        d.append(Data("\r\n".utf8))
        return verbindung.schreibe(d)
    }
}

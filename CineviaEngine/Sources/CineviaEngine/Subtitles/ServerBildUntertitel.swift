import CoreGraphics
import Foundation
import ImageIO

/// Zeitplan eines Bilduntertitels vom Server (`GET /dateien/{id}/untertitel/{spur}?format=bilder`, Protokoll
/// `UntertitelBilder`, Erweiterung `untertitel_bilder`). Zeiten in Sekunden ab Beginn der Datei bzw. Playlist,
/// Lage und Groesse im Raum `aufloesung` (Videoflaeche).
public struct ServerBildZeitplan: Decodable, Sendable, Equatable {
    public struct Groesse: Decodable, Sendable, Equatable {
        public var breite: Int
        public var hoehe: Int
    }

    public struct Eintrag: Decodable, Sendable, Equatable {
        public var nummer: Int
        public var start: Double
        public var ende: Double
        /// Pfad zum PNG, meist absolut ab der Serverwurzel (`/api/v1/dateien/…/bilder/3`)
        public var bild: String
        public var x: Int
        public var y: Int
        public var breite: Int
        public var hoehe: Int
        public var erzwungen: Bool?
    }

    public var spur: Int
    public var aufloesung: Groesse
    public var eintraege: [Eintrag]
}

/// Der Server liest die Bildspur eines Abbilds (DVD, Blu-ray, M2TS) noch zum ersten Mal: `503 untertitel_wird_gelesen`
/// mit `prozent` und `Retry-After` (5 s, 30 s wenn andere warten). Die Spur bleibt gewaehlt, die App fragt nach der
/// genannten Zeit wieder.
public struct ServerUntertitelWirdGelesen: Error, Sendable, Equatable {
    public var prozent: Int?
    /// Durchlaeufe vor diesem am Server
    public var vor: Int?
    public var wiederholenNach: Double

    public init(prozent: Int?, vor: Int?, wiederholenNach: Double) {
        self.prozent = prozent; self.vor = vor; self.wiederholenNach = wiederholenNach
    }

    /// Aus einer 503-Antwort (Problem+JSON mit `code` und `detail_werte`); nil, wenn es ein anderer Fehler ist
    public static func aus(status: Int, kopf: [AnyHashable: Any], daten: Data) -> ServerUntertitelWirdGelesen? {
        guard status == 503, let j = try? JSONSerialization.jsonObject(with: daten) as? [String: Any],
              j["code"] as? String == "untertitel_wird_gelesen" || j["detail_code"] as? String == "untertitel_wird_gelesen" else { return nil }
        let w = j["detail_werte"] as? [String: Any]
        let retry = kopf.first { ($0.key as? String)?.lowercased() == "retry-after" }.flatMap { Double("\($0.value)") }
        // Mindestens 2 s, hoechstens 60 s (der Server nennt 5 oder 30)
        return ServerUntertitelWirdGelesen(prozent: (w?["prozent"] as? NSNumber)?.intValue, vor: (w?["vor"] as? NSNumber)?.intValue,
                                           wiederholenNach: min(60, max(2, retry ?? 5)))
    }
}

/// Eine Bilduntertitelspur, deren Bilder der Server als PNG liefert. Die Engine fragt je Takt nach dem Bild zur Zeit
/// und laesst die naechsten vorladen. Pi-schonend: der Zeitplan erst bei der Wahl der Spur, hoechstens zwei
/// Bildanfragen gleichzeitig, nur die naechsten `vorlauf` Bilder, Zwischenspeicher hoechstens `grenze` Bilder; ein Bild,
/// das zweimal scheitert, wird nicht mehr geholt.
public final class ServerBildSpur: @unchecked Sendable {
    /// Laedt eine Adresse (Zeitplan oder PNG); wirft bei Fehler oder Status ausser 200
    public typealias Holer = @Sendable (URL) async throws -> Data

    public struct Statistik: Sendable, Codable, Equatable {
        /// "wartet", "laedt", "bereit", "fehler: …"
        public var zeitplan = "wartet"
        public var eintraege = 0
        public var erzwungene = 0
        public var bilderGeladen = 0
        public var bytes = 0
        public var fehler = 0
        public var imFlug = 0
        public var hoechstensImFlug = 0
        public var zwischenspeicher = 0
        /// Bild war zur Zeit faellig, aber noch nicht da (zu spaet vorgeladen)
        public var verpasst = 0
        /// Server liest die Spur noch (503 untertitel_wird_gelesen): Fortschritt und wie oft die App wieder gefragt hat
        public var wirdGelesenProzent: Int?
        public var wirdGelesenAnfragen = 0
    }

    public static let gleichzeitig = 2
    public static let vorlauf = 4
    public static let grenze = 12

    public let zeitplanURL: URL
    private let holen: Holer
    private let lock = NSLock()
    private var plan: ServerBildZeitplan?
    private var planLaden: Task<Void, Never>?
    private var bilder: [Int: CGImage] = [:]
    /// Reihenfolge der Nutzung (zuletzt gebraucht hinten)
    private var nutzung: [Int] = []
    private var laufend: Set<Int> = []
    private var versuche: [Int: Int] = [:]
    private var stat = Statistik()
    private var zuletztFaellig: Int?
    /// Nach dem Laden eines Bildes oder des Zeitplans (die Engine zeichnet dann neu, auch im Pausenzustand)
    public var geladen: (@Sendable () -> Void)?

    public init(zeitplan: URL, holen: @escaping Holer) {
        zeitplanURL = zeitplan
        self.holen = holen
    }

    /// Mit Kopfzeilen (Token) und eigener URLSession (festgenagelter Schluessel), wie der Bereichsleser der Engine
    public convenience init(zeitplan: URL, kopf: [String: String], sitzung: URLSession?) {
        let s = sitzung ?? .shared
        self.init(zeitplan: zeitplan) { url in
            try await Self.hole(url, kopf: kopf, sitzung: s)
        }
    }

    /// Eine Adresse des Servers mit 200 holen (Zeitplan, PNG, Untertiteldatei). `503 untertitel_wird_gelesen` kommt als
    /// `ServerUntertitelWirdGelesen` an; `503 datei_in_bewegung` wartet die Zeit des Servers ab und fragt erneut
    /// (DateiBewegung), ein `404` danach ist endgueltig.
    static func hole(_ url: URL, kopf: [String: String], sitzung s: URLSession) async throws -> Data {
        try await DateiBewegung.geteilt.warte(weg: DateiBewegung.weg(url), datei: DateiBewegung.dateiID(url), aufgegeben: { _ in
            URLError(.badServerResponse, userInfo: ["status": 503])
        }) {
            var r = URLRequest(url: url, timeoutInterval: 20)
            for (k, v) in kopf { r.setValue(v, forHTTPHeaderField: k) }
            let (daten, antwort) = try await s.data(for: r)
            let http = antwort as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if let w = ServerUntertitelWirdGelesen.aus(status: status, kopf: http?.allHeaderFields ?? [:], daten: daten) { throw w }
            if let b = DateiInBewegung.aus(status: status, kopf: http?.allHeaderFields ?? [:], daten: daten) { throw b }
            guard status == 200 else { throw URLError(.badServerResponse, userInfo: ["status": status]) }
            return daten
        }
    }

    public var statistik: Statistik {
        lock.withLock {
            var s = stat
            s.imFlug = laufend.count
            s.zwischenspeicher = bilder.count
            return s
        }
    }

    public var zeitplan: ServerBildZeitplan? { lock.withLock { plan } }

    /// Zeitplan laden (einmal; nach einem Fehler beim naechsten Aufruf erneut)
    public func starten() {
        let los: Bool = lock.withLock {
            guard plan == nil, planLaden == nil else { return false }
            stat.zeitplan = "laedt"
            return true
        }
        guard los else { return }
        let t = Task { [weak self] in
            // 503 untertitel_wird_gelesen: nach Retry-After wieder fragen, solange die Spur besteht (Task abgebrochen
            // oder Spur weg: Ende). Waehrend des Wartens haelt die Schleife die Spur nicht fest.
            while !Task.isCancelled {
                guard let warten = await self?.zeitplanVersuch() else { return }
                try? await Task.sleep(for: .seconds(warten))
            }
        }
        lock.withLock { if plan == nil, !stat.zeitplan.hasPrefix("fehler") { planLaden = t } }
    }

    /// Ein Versuch, den Zeitplan zu holen; Rueckgabe: Sekunden bis zum naechsten Versuch (nil: fertig oder Fehler)
    private func zeitplanVersuch() async -> Double? {
        do {
            let daten = try await holen(zeitplanURL)
            var p = try JSONDecoder().decode(ServerBildZeitplan.self, from: daten)
            p.eintraege.sort { $0.start < $1.start }
            lock.withLock {
                plan = p
                stat.zeitplan = "bereit"
                stat.wirdGelesenProzent = nil
                stat.eintraege = p.eintraege.count
                stat.erzwungene = p.eintraege.filter { $0.erzwungen == true }.count
                planLaden = nil
            }
        } catch let w as ServerUntertitelWirdGelesen {
            lock.withLock {
                stat.zeitplan = "wird gelesen" + (w.prozent.map { " \($0) %" } ?? "")
                stat.wirdGelesenProzent = w.prozent
                stat.wirdGelesenAnfragen += 1
            }
            geladen?()
            return w.wiederholenNach
        } catch {
            lock.withLock {
                stat.zeitplan = "fehler: \(Self.kurz(error))"
                stat.wirdGelesenProzent = nil
                planLaden = nil
            }
        }
        geladen?()
        return nil
    }

    /// Wartet der Zeitplan auf den Server (503 untertitel_wird_gelesen)? Dann der Fortschritt in Prozent (oder -1)
    public var wirdGelesen: Int? {
        lock.withLock { stat.zeitplan.hasPrefix("wird gelesen") ? (stat.wirdGelesenProzent ?? -1) : nil }
    }

    /// Laden beenden (Spur abgewaehlt)
    public func beenden() {
        // Abbrechen ausserhalb des Locks: Abbruch-Handler laufen synchron (docs/engine-nebenlaeufigkeit.md)
        let t = lock.withLock { () -> Task<Void, Never>? in defer { planLaden = nil }; return planLaden }
        t?.cancel()
    }

    /// Index des Eintrags, der zur Zeit `t` sichtbar ist (der letzte mit start <= t < ende)
    static func index(_ e: [ServerBildZeitplan.Eintrag], at t: Double, nurErzwungen: Bool) -> Int? {
        // Binaersuche: erster Eintrag mit start > t
        var lo = 0, hi = e.count
        while lo < hi {
            let m = (lo + hi) / 2
            if e[m].start <= t { lo = m + 1 } else { hi = m }
        }
        var i = lo - 1
        // Ueberlappungen sind selten; einige zurueck genuegt
        var schritte = 0
        while i >= 0, schritte < 8 {
            if e[i].ende > t, !nurErzwungen || e[i].erzwungen == true { return i }
            i -= 1
            schritte += 1
        }
        return nil
    }

    /// Das Bild zur Zeit `t` (Sekunden auf der Zeitachse der Engine, Versatz schon abgezogen); nil, wenn keins
    /// sichtbar ist oder es noch nicht geladen ist.
    public func bild(at t: Double, nurErzwungen: Bool = false) -> SubtitleImage? {
        lock.withLock {
            guard let p = plan, let i = Self.index(p.eintraege, at: t, nurErzwungen: nurErzwungen) else {
                zuletztFaellig = nil
                return nil
            }
            let e = p.eintraege[i]
            guard let img = bilder[e.nummer] else {
                if zuletztFaellig != e.nummer { zuletztFaellig = e.nummer; stat.verpasst += 1 }
                return nil
            }
            zuletztFaellig = e.nummer
            if let k = nutzung.firstIndex(of: e.nummer) { nutzung.remove(at: k) }
            nutzung.append(e.nummer)
            return SubtitleImage(image: img, frame: CGRect(x: e.x, y: e.y, width: e.breite, height: e.hoehe),
                                 canvas: CGSize(width: max(p.aufloesung.breite, 1), height: max(p.aufloesung.hoehe, 1)),
                                 time: Nanoseconds.from(seconds: e.start))
        }
    }

    /// Das sichtbare und die naechsten `vorlauf` Bilder ab `t` holen, hoechstens `gleichzeitig` Anfragen im Flug.
    public func vorladen(ab t: Double, nurErzwungen: Bool = false) {
        let auftraege: [(Int, URL)] = lock.withLock {
            guard let p = plan, !p.eintraege.isEmpty else { return [] }
            // ab dem sichtbaren, sonst ab dem naechsten
            var i = Self.index(p.eintraege, at: t, nurErzwungen: nurErzwungen)
                ?? p.eintraege.firstIndex { $0.start > t } ?? p.eintraege.count
            var gewollt: [ServerBildZeitplan.Eintrag] = []
            while i < p.eintraege.count, gewollt.count < Self.vorlauf {
                let e = p.eintraege[i]
                if !nurErzwungen || e.erzwungen == true { gewollt.append(e) }
                i += 1
            }
            var neu: [(Int, URL)] = []
            for e in gewollt where bilder[e.nummer] == nil && !laufend.contains(e.nummer) && versuche[e.nummer, default: 0] < 2 {
                guard laufend.count < Self.gleichzeitig else { break }
                guard let url = URL(string: e.bild, relativeTo: zeitplanURL)?.absoluteURL else { continue }
                laufend.insert(e.nummer)
                versuche[e.nummer, default: 0] += 1
                stat.hoechstensImFlug = max(stat.hoechstensImFlug, laufend.count)
                neu.append((e.nummer, url))
            }
            // Platz schaffen: zuerst Bilder, die nicht gewollt sind, die am laengsten nicht gebraucht wurden
            let behalten = Set(gewollt.map(\.nummer))
            while bilder.count + neu.count > Self.grenze,
                  let alt = nutzung.first(where: { !behalten.contains($0) }) ?? bilder.keys.first(where: { !behalten.contains($0) }) {
                bilder[alt] = nil
                nutzung.removeAll { $0 == alt }
            }
            return neu
        }
        for (nummer, url) in auftraege {
            Task { [weak self] in
                guard let self else { return }
                var img: CGImage?
                var groesse = 0
                do {
                    let daten = try await holen(url)
                    groesse = daten.count
                    img = Self.png(daten)
                } catch {}
                lock.withLock {
                    laufend.remove(nummer)
                    if let img {
                        bilder[nummer] = img
                        nutzung.append(nummer)
                        stat.bilderGeladen += 1
                        stat.bytes += groesse
                    } else {
                        stat.fehler += 1
                    }
                }
                geladen?()
            }
        }
    }

    static func png(_ daten: Data) -> CGImage? {
        guard let q = CGImageSourceCreateWithData(daten as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(q, 0, nil)
    }

    static func kurz(_ e: any Error) -> String {
        if let u = e as? URLError, let s = u.userInfo["status"] as? Int { return "HTTP \(s)" }
        if e is ServerUntertitelWirdGelesen { return "HTTP 503" }
        if e is DecodingError { return "Zeitplan unlesbar" }
        return (e as NSError).localizedDescription
    }
}

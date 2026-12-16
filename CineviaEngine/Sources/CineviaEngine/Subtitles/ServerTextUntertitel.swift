import Foundation

/// Ein Text-Untertitel einer Untertiteldatei, Zeiten in Sekunden ab Beginn der Datei (wie der Server sie liefert).
public struct TextDateiCue: Sendable, Equatable {
    public var start: Double
    public var ende: Double
    public var text: String
}

/// Untertiteldateien als Text: WebVTT (Abruf `format=webvtt`, der Server wandelt SRT und ASS/SSA) und SRT (Original
/// `format=roh`, Weg `datei`). Stil minimal: Auszeichnung (`<i>`, `<c.x>`, `<v Name>`, Zeitmarken im Cue) und
/// Cue-Einstellungen (`line:`, `align:`) fallen weg, Zeilenumbrueche bleiben, Entitaeten werden aufgeloest.
public enum TextUntertitelDatei {
    /// Alle Cues der Datei, nach Startzeit sortiert. Bloecke ohne `-->` (Kopf `WEBVTT`, `NOTE`, `STYLE`, `REGION`, kaputte
    /// Eintraege) fallen weg, ebenso Cues ohne Text oder mit Ende vor dem Start.
    public static func cues(_ roh: String) -> [TextDateiCue] {
        var s = roh
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        s = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var r: [TextDateiCue] = []
        var block: [Substring] = []
        func abschliessen() {
            defer { block.removeAll(keepingCapacity: true) }
            guard let z = block.firstIndex(where: { $0.contains("-->") }) else { return }
            let teile = block[z].components(separatedBy: "-->")
            guard teile.count == 2, let a = zeit(teile[0]),
                  let b = zeit(teile[1].split(separator: " ", omittingEmptySubsequences: true).first.map(String.init) ?? "")
            else { return }
            let text = bereinigt(block[(z + 1)...].joined(separator: "\n"))
            guard !text.isEmpty, b > a else { return }
            r.append(TextDateiCue(start: a, ende: b, text: text))
        }
        for zeile in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if zeile.trimmingCharacters(in: .whitespaces).isEmpty { abschliessen() } else { block.append(zeile) }
        }
        abschliessen()
        // stabil nach Start (gleiche Startzeit: Reihenfolge der Datei)
        return r.enumerated().sorted { $0.element.start != $1.element.start ? $0.element.start < $1.element.start : $0.offset < $1.offset }
            .map(\.element)
    }

    /// `hh:mm:ss.mmm`, `mm:ss.mmm` oder SRT `hh:mm:ss,mmm` in Sekunden
    static func zeit(_ roh: String) -> Double? {
        let t = roh.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let teile = t.split(separator: ":")
        guard (2...3).contains(teile.count) else { return nil }
        var sek = 0.0
        for (i, p) in teile.enumerated() {
            guard let v = Double(p), v >= 0 else { return nil }
            // nur der letzte Teil darf Nachkommastellen haben
            if i < teile.count - 1, p.contains(".") { return nil }
            sek = sek * 60 + v
        }
        return sek
    }

    static func bereinigt(_ s: String) -> String {
        var out = s.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\{\\[^}]*\}"#, with: "", options: .regularExpression)
        for (e, z) in [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", "\u{00A0}"), ("&lrm;", "\u{200E}"), ("&rlm;", "\u{200F}"),
                       ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: e, with: z)
        }
        return out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Eine Untertiteldatei neben dem Film (Spur ab 10001, `GET /dateien/{id}/untertitel`), die der Server als Text liefert.
/// Pi-schonend: geholt wird erst bei der Wahl der Spur, einmal je Oeffnen (eine Datei ist hoechstens 8 MB, meist unter
/// 100 kB); nach einem Fehler beim naechsten Waehlen erneut.
public final class ServerTextSpur: @unchecked Sendable {
    public struct Statistik: Sendable, Codable, Equatable {
        /// "wartet", "laedt", "bereit", "fehler: …"
        public var zustand = "wartet"
        public var cues = 0
        public var bytes = 0
        public var anfragen = 0
        /// "webvtt" oder "roh"
        public var format = ""
    }

    public let url: URL
    private let holen: ServerBildSpur.Holer
    private let lock = NSLock()
    private var liste: [TextDateiCue]?
    private var laden: Task<Void, Never>?
    private var laengste = 0.0
    private var stat = Statistik()
    /// Nach dem Laden (die Engine zeichnet dann neu, auch im Pausenzustand)
    public var geladen: (@Sendable () -> Void)?

    public init(url: URL, holen: @escaping ServerBildSpur.Holer) {
        self.url = url
        self.holen = holen
        stat.format = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "format" }?.value ?? "webvtt"
    }

    /// Mit Kopfzeilen (Token) und eigener URLSession, wie die Bildspur
    public convenience init(url: URL, kopf: [String: String], sitzung: URLSession?) {
        let s = sitzung ?? .shared
        self.init(url: url) { u in
            // wie die Bildspur: 503 datei_in_bewegung wartet die Zeit des Servers ab
            try await ServerBildSpur.hole(u, kopf: kopf, sitzung: s)
        }
    }

    public var statistik: Statistik { lock.withLock { stat } }
    public var cues: [TextDateiCue]? { lock.withLock { liste } }

    /// Datei holen (einmal; nach einem Fehler beim naechsten Aufruf erneut)
    public func starten() {
        let los: Bool = lock.withLock {
            guard liste == nil, laden == nil else { return false }
            stat.zustand = "laedt"
            stat.anfragen += 1
            return true
        }
        guard los else { return }
        let t = Task { [weak self] in
            guard let self else { return }
            do {
                let daten = try await holen(url)
                guard !Task.isCancelled else { return }
                let text = String(data: daten, encoding: .utf8) ?? String(decoding: daten, as: UTF8.self)
                let c = TextUntertitelDatei.cues(text)
                lock.withLock {
                    liste = c
                    laengste = c.map { $0.ende - $0.start }.max() ?? 0
                    stat.zustand = "bereit"
                    stat.cues = c.count
                    stat.bytes = daten.count
                    laden = nil
                }
            } catch {
                lock.withLock {
                    stat.zustand = Task.isCancelled ? "wartet" : "fehler: \(ServerBildSpur.kurz(error))"
                    laden = nil
                }
            }
            geladen?()
        }
        lock.withLock { if liste == nil, stat.zustand == "laedt" { laden = t } }
    }

    /// Laden abbrechen (Spur abgewaehlt, neues Oeffnen)
    public func beenden() {
        // Abbrechen ausserhalb des Locks: Abbruch-Handler laufen synchron (docs/engine-nebenlaeufigkeit.md)
        let t = lock.withLock { () -> Task<Void, Never>? in defer { laden = nil }; return laden }
        t?.cancel()
    }

    /// Alle zur Zeit `t` (Sekunden ab Beginn der Datei) sichtbaren Cues, zeilenweise verbunden
    public func text(at t: Double) -> String? {
        lock.withLock {
            guard let l = liste, !l.isEmpty else { return nil }
            // letzter Cue mit start <= t (binaere Suche), dann rueckwaerts, solange einer noch laufen kann
            var lo = 0, hi = l.count
            while lo < hi {
                let m = (lo + hi) / 2
                if l[m].start <= t { lo = m + 1 } else { hi = m }
            }
            var aktiv: [String] = []
            var i = lo - 1
            while i >= 0, l[i].start >= t - laengste {
                if l[i].ende > t { aktiv.append(l[i].text) }
                i -= 1
            }
            return aktiv.isEmpty ? nil : aktiv.reversed().joined(separator: "\n")
        }
    }
}

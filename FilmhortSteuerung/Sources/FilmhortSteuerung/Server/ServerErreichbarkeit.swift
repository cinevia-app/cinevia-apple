import Foundation

/// Erreichbarkeit der Server, wie der `MediathekClient` sie erlebt (Auftrag Engine 12, Punkt 1: Server weg und wieder
/// da). Jede Anfrage meldet, ob eine Antwort kam (auch 4xx/5xx: der Server lebt) oder die Verbindung scheiterte
/// (abgelehnt, Zeitueberschreitung, abgerissen). Scheitert sie, gilt der Server als getrennt, bis eine Probe
/// (`MediathekClient.pruefung`) wieder durchkommt. Solange weisen gewoehnliche Anfragen an ihn sofort ab, ohne das Netz zu
/// fragen: so gibt es waehrend eines Ausfalls keine Anfrageschleifen, nur die Proben im Abstand 2, 4, 8 … 60 s (der
/// Waechter der App plant sie).
///
/// Abbrueche (`URLError.cancelled`, `CancellationError`, etwa eine verlassene Ansicht) zaehlen nicht.
public final class ServerErreichbarkeit: @unchecked Sendable {
    public static let geteilt = ServerErreichbarkeit()

    public struct Stand: Sendable, Equatable {
        public var getrennt: Bool
        /// Letzter Verbindungsfehler (Text des Systems)
        public var fehler: String?
        /// Seit wann getrennt bzw. wann zuletzt eine Antwort kam
        public var seit: Date
        /// Ohne Netz abgewiesene Anfragen seit der Trennung
        public var abgewiesen: Int
    }

    private let sperre = NSLock()
    private var staende: [String: Stand] = [:]
    private var beobachter: [UUID: @Sendable (String, Stand) -> Void] = [:]

    public init() {}

    /// Stand eines Servers (Adresse ohne Schraegstrich am Ende); nil = noch nichts erlebt
    public func stand(_ adresse: String) -> Stand? {
        sperre.withLock { staende[Self.schluessel(adresse)] }
    }

    public func istGetrennt(_ adresse: String) -> Bool {
        stand(adresse)?.getrennt == true
    }

    /// Beobachter fuer Wechsel getrennt/verbunden (nur Wechsel, nicht jede Anfrage); Rueckgabe zum Abmelden
    @discardableResult
    public func beobachte(_ f: @escaping @Sendable (String, Stand) -> Void) -> UUID {
        let id = UUID()
        sperre.withLock { beobachter[id] = f }
        return id
    }

    public func abmelden(_ id: UUID) {
        sperre.withLock { _ = beobachter.removeValue(forKey: id) }
    }

    /// Eine Antwort kam (gleich welcher Status)
    public func antwort(_ adresse: String) {
        melde(adresse, getrennt: false, fehler: nil)
    }

    /// Die Verbindung scheiterte
    public func verbindungsfehler(_ adresse: String, _ fehler: Error) {
        guard Self.zaehlt(fehler) else { return }
        melde(adresse, getrennt: true, fehler: Self.text(fehler, adresse: adresse))
    }

    /// Den Beobachtern den Stand noch einmal melden (ein Beobachter kannte den Server noch nicht, als er wechselte)
    public func erneutMelden(_ adresse: String) {
        let k = Self.schluessel(adresse)
        let (s, liste) = sperre.withLock { (staende[k], Array(beobachter.values)) }
        guard let s else { return }
        for f in liste { f(k, s) }
    }

    /// Eine Anfrage wurde ohne Netz abgewiesen (zaehlt fuer die Diagnose)
    func abgewiesen(_ adresse: String) {
        sperre.withLock { staende[Self.schluessel(adresse)]?.abgewiesen += 1 }
    }

    /// Fuer Tests und beim Trennen vom Server: Stand vergessen
    public func vergessen(_ adresse: String) {
        sperre.withLock { _ = staende.removeValue(forKey: Self.schluessel(adresse)) }
    }

    private func melde(_ adresse: String, getrennt: Bool, fehler: String?) {
        let k = Self.schluessel(adresse)
        let (wechsel, neu, liste): (Bool, Stand, [@Sendable (String, Stand) -> Void]) = sperre.withLock {
            let alt = staende[k]
            var s = alt ?? Stand(getrennt: getrennt, fehler: fehler, seit: Date(), abgewiesen: 0)
            let wechsel = (alt?.getrennt ?? false) != getrennt
            if wechsel { s.seit = Date(); s.abgewiesen = 0 }
            s.getrennt = getrennt
            if getrennt { s.fehler = fehler } else if !wechsel, alt != nil { s.seit = Date() }
            staende[k] = s
            return (wechsel, s, Array(beobachter.values))
        }
        if wechsel { for f in liste { f(k, neu) } }
    }

    /// Verbindungsfehler, die den Server als weg zaehlen: alles ausser Abbruch
    public static func zaehlt(_ fehler: Error) -> Bool {
        if fehler is CancellationError { return false }
        if let u = fehler as? URLError, u.code == .cancelled { return false }
        return true
    }

    /// Anfang des Textes, wenn das lokale Netz gesperrt ist (`lokalesNetzGesperrt`); die App erkennt daran den Fall
    public static let lokalesNetzText = "lokales Netz gesperrt"

    /// Kurzer Text: "Verbindung abgelehnt (-1004)"; mit `adresse` erkennt er das gesperrte lokale Netz
    public static func text(_ fehler: Error, adresse: String? = nil) -> String {
        guard let u = fehler as? URLError else { return "\(fehler)" }
        if let adresse, lokalesNetzGesperrt(u, adresse: adresse) {
            return "\(lokalesNetzText) oder kein Netz (\(u.code.rawValue))"
        }
        let name: String = switch u.code {
        case .cannotConnectToHost: "Verbindung abgelehnt"
        case .timedOut: "Zeitueberschreitung"
        case .networkConnectionLost: "Verbindung abgerissen"
        case .notConnectedToInternet: "kein Netz"
        case .cannotFindHost, .dnsLookupFailed: "Rechner unbekannt"
        case .secureConnectionFailed: "TLS gescheitert"
        default: u.localizedDescription
        }
        return "\(name) (\(u.code.rawValue))"
    }

    /// Befund iPad 7: frisch installiert meldete die App "keine Verbindung zum Internet" fuer einen Server im Heimnetz.
    /// So meldet iOS (und macOS ab 15) eine fehlende Freigabe fuer das lokale Netz: `notConnectedToInternet` (-1009),
    /// obwohl WLAN da ist. Ohne jedes Netz kommt derselbe Code; der Text nennt deshalb beides. Lokal heisst: private
    /// IPv4-Adressen (10/8, 172.16/12, 192.168/16, 169.254/16), IPv6 fe80::/10 und fc00::/7, Namen auf .local.
    public static func lokalesNetzGesperrt(_ u: URLError, adresse: String) -> Bool {
        guard u.code == .notConnectedToInternet, let host = URLComponents(string: adresse)?.host?.lowercased() else { return false }
        return istLokal(host)
    }

    static func istLokal(_ host: String) -> Bool {
        if host.hasSuffix(".local") { return true }
        let teile = host.split(separator: ".").compactMap { Int($0) }
        if teile.count == 4 {
            switch (teile[0], teile[1]) {
            case (10, _), (192, 168), (169, 254): return true
            case (172, let b): return (16...31).contains(b)
            default: return false
            }
        }
        let h = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return h.hasPrefix("fe8") || h.hasPrefix("fe9") || h.hasPrefix("fea") || h.hasPrefix("feb")
            || h.hasPrefix("fc") || h.hasPrefix("fd")
    }

    static func schluessel(_ adresse: String) -> String {
        adresse.hasSuffix("/") ? String(adresse.dropLast()) : adresse
    }
}

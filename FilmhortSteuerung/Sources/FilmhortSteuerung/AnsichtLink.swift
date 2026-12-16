import Foundation

/// Deep Link der App (URL-Schema aus `Produkt.urlSchema`, Build-Einstellung PRODUKT_URL_SCHEMA). Ein Link fuehrt zu einer
/// Ansicht oder startet eine Wiedergabe, egal ob er vom System kommt (Top Shelf, `simctl openurl`, Safari),
/// aus `link_oeffnen` oder aus der Antwort von `ansicht_bild`.
///
///     <schema>://auswahl | server | mediathek | einstellungen | wiedergabe
///     <schema>://mediathek?suche=<text>
///     <schema>://serie/<schluessel>
///     <schema>://titel/<titel_id>
///     <schema>://abspielen/<titel_id>[?datei=<datei_id>][&position=<s>]   (ohne position: Weiterschauen-Stand des Servers)
///
/// Titel, Serie und Abspielen tragen mit mehreren Servern dazu `server=<server_id>` (Serverwahl Stufe B): die IDs gelten
/// nur auf dem Server, der sie vergeben hat. Ohne `server` gilt der eingetragene (aeltere Links bleiben gueltig).
public enum AnsichtLink: Sendable, Equatable {
    case auswahl
    case server
    case mediathek(suche: String?)
    case einstellungen
    case wiedergabe
    case serie(String)
    case titel(String)
    case abspielen(titel: String, datei: String?, position: Double?)

    /// Liest einen Link; nil, wenn Schema oder Ziel nicht passen.
    public init?(_ url: URL, schema: String) {
        guard url.scheme?.lowercased() == schema.lowercased(), let host = url.host(percentEncoded: false)?.lowercased() else { return nil }
        let teile = url.pathComponents.filter { $0 != "/" }
        let abfrage = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func wert(_ n: String) -> String? { abfrage.first { $0.name == n }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        switch (host, teile.count) {
        case ("auswahl", 0): self = .auswahl
        case ("server", 0): self = .server
        case ("mediathek", 0): self = .mediathek(suche: wert("suche"))
        case ("einstellungen", 0): self = .einstellungen
        case ("wiedergabe", 0): self = .wiedergabe
        case ("serie", 1): self = .serie(teile[0])
        case ("titel", 1): self = .titel(teile[0])
        case ("abspielen", 1):
            var p: Double?
            if let s = wert("position") {
                guard let d = Double(s), d >= 0, d.isFinite else { return nil }
                p = d
            }
            self = .abspielen(titel: teile[0], datei: wert("datei"), position: p)
        default: return nil
        }
    }

    public init?(_ text: String, schema: String) {
        guard let u = URL(string: text) else { return nil }
        self.init(u, schema: schema)
    }

    /// `server=<server_id>` eines Links (nil ohne oder leer)
    public static func server(_ text: String) -> String? {
        guard let u = URL(string: text) else { return nil }
        return URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "server" }?.value
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Haengt `server` nur bei Titel, Serie und Abspielen an (die anderen Ziele gelten auf jedem Server)
    public var traegtServer: Bool {
        switch self {
        case .titel, .serie, .abspielen: true
        default: false
        }
    }

    /// Der Link als Text, mit `server=<server_id>` bei Titel, Serie und Abspielen
    public func text(schema: String, server: String?) -> String {
        guard let server, !server.isEmpty, traegtServer, var k = URLComponents(string: text(schema: schema)) else { return text(schema: schema) }
        k.queryItems = (k.queryItems ?? []) + [URLQueryItem(name: "server", value: server)]
        return k.string ?? text(schema: schema)
    }

    /// Der Link als Text.
    public func text(schema: String) -> String {
        var k = URLComponents()
        k.scheme = schema
        var abfrage: [URLQueryItem] = []
        switch self {
        case .auswahl: k.host = "auswahl"
        case .server: k.host = "server"
        case .mediathek(let s):
            k.host = "mediathek"
            if let s, !s.isEmpty { abfrage.append(.init(name: "suche", value: s)) }
        case .einstellungen: k.host = "einstellungen"
        case .wiedergabe: k.host = "wiedergabe"
        case .serie(let id):
            k.host = "serie"
            k.path = "/" + id
        case .titel(let id):
            k.host = "titel"
            k.path = "/" + id
        case .abspielen(let t, let d, let p):
            k.host = "abspielen"
            k.path = "/" + t
            if let d { abfrage.append(.init(name: "datei", value: d)) }
            if let p { abfrage.append(.init(name: "position", value: p == p.rounded() ? String(Int(p)) : String(format: "%.3f", p))) }
        }
        if !abfrage.isEmpty { k.queryItems = abfrage }
        return k.string ?? "\(schema)://auswahl"
    }
}

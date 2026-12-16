import Foundation
import Network

/// Adressen aus Bonjour fuer `https://host:port` und die Zuordnung zu gekoppelten Servern (Befund Lauf AQ, offen.md 2a).
public enum BonjourAdresse {
    /// `host:port` der aufgeloesten Gegenstelle. Die Beschreibung einer `IPv4Address` aus Bonjour traegt die Schnittstelle
    /// (`192.168.178.148%en0`); damit ist `URL(string:)` nil. IPv4 daher ohne Schnittstelle, IPv6 mit Zone als `%25`
    /// (RFC 6874), nur wenn die Adresse eine Schnittstelle hat.
    public static func hostPort(_ h: NWEndpoint.Host, _ p: NWEndpoint.Port) -> String? {
        switch h {
        case .ipv4(let a):
            guard a.rawValue.count == 4 else { return nil }
            return a.rawValue.map(String.init).joined(separator: ".") + ":\(p.rawValue)"
        case .ipv6(let a):
            var t = "\(a)"
            if let i = t.firstIndex(of: "%") { t = String(t[..<i]) }
            if let z = a.interface?.name { t += "%25" + z }
            return "[\(t)]:\(p.rawValue)"
        case .name(let n, _):
            return "\(n):\(p.rawValue)"
        @unknown default:
            return nil
        }
    }

    /// Bonjour-Eintraege mit der `server_id` eines bekannten Servers (eingetragen oder geparkt) bekommen dessen Adresse,
    /// damit die Liste ihn einmal fuehrt und nicht zweimal unter zwei Adressen; doppelte Adressen fallen weg (der erste
    /// bleibt).
    public static func zuordnen(_ gefunden: [ServerEintrag], bekannte: [(serverId: String?, adresse: String)]) -> [ServerEintrag] {
        var gesehen = Set<String>()
        var aus: [ServerEintrag] = []
        for var e in gefunden {
            if let id = e.serverId, let b = bekannte.first(where: { $0.serverId == id }) { e.adresse = b.adresse }
            if gesehen.insert(e.adresse).inserted { aus.append(e) }
        }
        return aus
    }
}

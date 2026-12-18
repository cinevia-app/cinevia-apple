import Foundation
import Network

/// Addresses from Bonjour for `https://host:port` and the mapping to paired servers (finding run AQ, docs/offen.md 2a).
public enum BonjourAddress {
    /// `host:port` of the resolved peer. The description of an `IPv4Address` from Bonjour carries the interface
    /// (`192.168.178.148%en0`); with it `URL(string:)` is nil. Hence IPv4 without interface, IPv6 with the zone as `%25`
    /// (RFC 6874), only when the address has an interface.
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

    /// Bonjour entries with the `server_id` of a known server (configured or parked) get its address, so the list
    /// shows it once and not twice under two addresses; duplicate addresses are dropped (the first one
    /// stays).
    public static func match(_ found: [ServerEntry], known: [(serverId: String?, address: String)]) -> [ServerEntry] {
        var watched = Set<String>()
        var off: [ServerEntry] = []
        for var e in found {
            if let id = e.serverId, let b = known.first(where: { $0.serverId == id }) { e.address = b.address }
            if watched.insert(e.address).inserted { off.append(e) }
        }
        return off
    }
}

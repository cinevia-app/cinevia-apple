import Darwin
import Foundation
import Network

/// Pruefungen vor der Anmeldung.
enum Waechter {
    static let loopbackNamen: Set<String> = ["localhost", "127.0.0.1", "::1"]

    /// `Host` ohne Port, klein, ohne eckige Klammern.
    static func reinerHost(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespaces).lowercased()
        if h.hasPrefix("[") {
            if let e = h.firstIndex(of: "]") { h = String(h[h.index(after: h.startIndex)..<e]) }
        } else if let d = h.lastIndex(of: ":"), h.firstIndex(of: ":") == d {
            h = String(h[..<d])
        }
        if h.hasSuffix(".") { h.removeLast() }
        return h
    }

    /// DNS-Rebinding: Auf dem Loopback-Listener nur Loopback-Namen. Im LAN IP-Literale, `.local`-Namen,
    /// `localhost` und was im Zertifikat steht. Eine fremde Domain, die per DNS auf das Geraet zeigt,
    /// faellt durch.
    static func hostErlaubt(_ host: String, herkunft: Herkunft, tls: TLSIdentitaet.Info?) -> Bool {
        let h = reinerHost(host)
        if loopbackNamen.contains(h) { return true }
        guard herkunft.tls else { return false }
        if IPv4Address(h) != nil || IPv6Address(h) != nil { return true }
        if h.hasSuffix(".local") { return true }
        return tls?.dnsNamen.contains { $0.lowercased() == h } ?? false
    }
}

enum Netz {
    /// IPv4-Adressen der aktiven Schnittstellen ausser Loopback (fuer Anzeige und Zertifikat).
    static func lanAdressen() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let erste = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var ergebnis: [String] = []
        for p in sequence(first: erste, next: { $0.pointee.ifa_next }) {
            let flags = Int32(p.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let a = p.pointee.ifa_addr,
                  Int32(a.pointee.sa_family) == AF_INET else { continue }
            var puffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a, socklen_t(a.pointee.sa_len), &puffer, socklen_t(puffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let s = String(decoding: puffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if !s.hasPrefix("169.254."), !ergebnis.contains(s) { ergebnis.append(s) }
            }
        }
        return ergebnis
    }
}

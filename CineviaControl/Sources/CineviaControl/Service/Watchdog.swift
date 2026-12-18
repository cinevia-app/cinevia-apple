import Darwin
import Foundation
import Network

/// Checks before authentication.
enum Watchdog {
    static let loopbackNames: Set<String> = ["localhost", "127.0.0.1", "::1"]

    /// `Host` without port, lower case, without square brackets.
    static func bareHost(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespaces).lowercased()
        if h.hasPrefix("[") {
            if let e = h.firstIndex(of: "]") { h = String(h[h.index(after: h.startIndex)..<e]) }
        } else if let d = h.lastIndex(of: ":"), h.firstIndex(of: ":") == d {
            h = String(h[..<d])
        }
        if h.hasSuffix(".") { h.removeLast() }
        return h
    }

    /// DNS rebinding: on the loopback listener only loopback names. In the LAN IP literals, `.local` names,
    /// `localhost` and what the certificate says. A foreign domain pointing to the device via DNS
    /// fails.
    static func isHostAllowed(_ host: String, origin: Origin, tls: TLSIdentity.Info?) -> Bool {
        let h = bareHost(host)
        if loopbackNames.contains(h) { return true }
        guard origin.tls else { return false }
        if IPv4Address(h) != nil || IPv6Address(h) != nil { return true }
        if h.hasSuffix(".local") { return true }
        return tls?.dnsNames.contains { $0.lowercased() == h } ?? false
    }
}

enum NetworkInfo {
    /// IPv4 addresses of the active interfaces except loopback (for display and certificate).
    static func lanAddresses() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var result: [String] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(p.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let a = p.pointee.ifa_addr,
                  Int32(a.pointee.sa_family) == AF_INET else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(a, socklen_t(a.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let s = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                if !s.hasPrefix("169.254."), !result.contains(s) { result.append(s) }
            }
        }
        return result
    }
}
